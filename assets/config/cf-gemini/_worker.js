/**
 * Gemini API 出口代理（Cloudflare Worker）
 *
 * 只做上游转发与固定美国出口，不保存 key。调用方用 x-proxy-token 通行证
 * 自带 Gemini key（x-goog-api-key / Authorization），key 由 rbw 经 CLIProxyAPI 下发。
 * 兼容 Gemini 原生接口（/v1beta/...）和 OpenAI 兼容接口（/v1/...）。
 *
 * 环境变量：
 *   PROXY_TOKEN     x-proxy-token 通行证（多个用逗号分隔；默认用 ACCESS_KEY）
 *   ACCESS_KEY      兼容旧配置；PROXY_TOKEN 未设置时作为通行证
 *   PROXY_HOST      允许的域名（多个用逗号分隔；不填或 * 则不校验）
 *   UPSTREAM_ORIGIN 默认 https://generativelanguage.googleapis.com
 *
 * 绑定：
 *   US_EGRESS  Durable Object（UsEgress），上游请求固定到美国出口
 */

const DEFAULT_UPSTREAM_ORIGIN = "https://generativelanguage.googleapis.com";

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, PUT, PATCH, DELETE, OPTIONS",
  "Access-Control-Allow-Headers": [
    "Content-Type",
    "Accept",
    "Authorization",
    "x-api-key",
    "x-goog-api-key",
    "x-goog-api-client",
    "x-client-data",
    "x-proxy-token",
    "anthropic-version",
    "anthropic-beta",
    "anthropic-dangerous-direct-browser-access",
    "openai-organization",
    "openai-project",
  ].join(", "),
  "Access-Control-Expose-Headers": "Content-Type, Content-Length, X-Request-Id",
  "Access-Control-Max-Age": "86400",
};

const DROP_RESPONSE_HEADERS = new Set([
  "content-encoding",
  "content-length",
  "transfer-encoding",
  "connection",
]);

const PASSTHROUGH_REQUEST_HEADERS = [
  "Content-Type",
  "Accept",
  "Authorization",
  "x-goog-api-key",
  "x-goog-api-client",
  "x-client-data",
  "x-goog-request-params",
  "x-goog-user-project",
  "x-goog-api-version",
  "anthropic-version",
  "anthropic-beta",
  "openai-organization",
  "openai-project",
];

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }

    const hostError = checkHost(url, env);
    if (hostError) return fail(hostError, 403);

    if (url.pathname === "/" || url.pathname === "/health") {
      return healthResponse(env);
    }

    const proxyToken = request.headers.get("x-proxy-token");
    if (proxyToken === null || !checkProxyToken(proxyToken, env)) {
      return fail("Unauthorized", 401);
    }
    if (!["GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"].includes(request.method)) {
      return fail("Method not allowed", 405);
    }

    return passthrough(request, env, url);
  },
};

function healthResponse(env) {
  return json({
    ok: true,
    service: "gemini-egress-proxy",
    upstream: upstreamOrigin(env),
    auth_required: Boolean((env.PROXY_TOKEN || env.ACCESS_KEY || "").trim()),
    us_egress: Boolean(env.US_EGRESS),
    endpoints: [
      "/v1beta/models",
      "/v1beta/models/{model}:generateContent",
      "/v1beta/models/{model}:streamGenerateContent?alt=sse",
      "/v1/chat/completions",
      "/v1/models",
    ],
  });
}

async function passthrough(request, env, url) {
  const targetPath = upstreamPath(url.pathname);
  const upstreamUrl = new URL(upstreamOrigin(env) + targetPath + url.search);

  const headers = new Headers();
  for (const name of PASSTHROUGH_REQUEST_HEADERS) {
    const value = request.headers.get(name);
    if (value !== null) headers.set(name, value);
  }
  for (const [name, value] of request.headers) {
    if (name.toLowerCase().startsWith("x-goog-")) headers.set(name, value);
  }

  let body;
  if (request.method !== "GET" && request.method !== "HEAD") {
    if (targetPath.startsWith("/v1beta/openai/")) {
      const rawBody = await request.text();
      body = normalizeOpenAIBody(rawBody, request.headers.get("Content-Type") || "");
    } else {
      body = request.body;
    }
  }

  let upstreamResponse;
  try {
    upstreamResponse = await upstreamFetch(env, upstreamUrl.toString(), {
      method: request.method,
      headers,
      body,
      redirect: "manual",
    });
  } catch {
    return fail("Bad gateway: failed to reach Gemini API", 502);
  }

  return proxyResponse(upstreamResponse);
}

function upstreamPath(pathname) {
  if (pathname === "/v1" || pathname === "/v1/") return "/v1beta/openai/models";
  if (pathname.startsWith("/v1/")) return "/v1beta/openai" + pathname.slice("/v1".length);
  return pathname;
}

function normalizeOpenAIBody(rawBody, contentType) {
  if (!contentType.toLowerCase().includes("application/json") || !rawBody) {
    return rawBody;
  }

  let body;
  try {
    body = JSON.parse(rawBody);
  } catch {
    return rawBody;
  }

  if (body && typeof body === "object" && !Array.isArray(body)) {
    if (body.max_completion_tokens != null && body.max_tokens == null) {
      body.max_tokens = body.max_completion_tokens;
    }
    delete body.max_completion_tokens;
    delete body.stream_options;
    delete body.parallel_tool_calls;
    delete body.prompt_cache_key;
    delete body.store;
    delete body.metadata;
  }

  return JSON.stringify(body);
}

function checkHost(url, env) {
  const raw = (env.PROXY_HOST || "").trim();
  if (!raw || raw === "*") return null;

  const allowed = raw
    .split(",")
    .map((h) => h.trim().toLowerCase())
    .filter(Boolean);

  if (allowed.includes(url.hostname.toLowerCase())) return null;
  return `Forbidden: hostname ${url.hostname} is not allowed`;
}

function checkProxyToken(token, env) {
  const raw = (env.PROXY_TOKEN || env.ACCESS_KEY || "").trim();
  if (!raw) return false;

  const allowed = raw
    .split(",")
    .map((k) => k.trim())
    .filter(Boolean);

  return allowed.includes(token);
}

function proxyResponse(upstreamResponse) {
  const responseHeaders = new Headers();
  for (const [name, value] of upstreamResponse.headers) {
    if (!DROP_RESPONSE_HEADERS.has(name.toLowerCase())) {
      responseHeaders.set(name, value);
    }
  }
  for (const [name, value] of Object.entries(CORS_HEADERS)) {
    responseHeaders.set(name, value);
  }
  responseHeaders.set("Cache-Control", "no-store");

  return new Response(upstreamResponse.body, {
    status: upstreamResponse.status,
    statusText: upstreamResponse.statusText,
    headers: responseHeaders,
  });
}

async function upstreamFetch(env, url, init) {
  const namespace = env.US_EGRESS;
  if (!namespace) return fetch(url, init);

  const id = namespace.idFromName("us");
  const stub = namespace.get(id, { locationHint: "wnam" });
  return stub.fetch(new Request(url, init));
}

export class UsEgress {
  constructor(state, env) {
    this.env = env;
  }

  async fetch(request) {
    const target = new URL(request.url);
    const allowed = new URL(upstreamOrigin(this.env)).origin;
    if (target.origin !== allowed) {
      return fail("Forbidden upstream origin", 403);
    }
    return fetch(request);
  }
}

function upstreamOrigin(env) {
  return (env.UPSTREAM_ORIGIN || DEFAULT_UPSTREAM_ORIGIN).replace(/\/+$/, "");
}

function json(data, status = 200) {
  return new Response(JSON.stringify(data, null, 2), {
    status,
    headers: {
      ...CORS_HEADERS,
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}

function fail(message, status) {
  return new Response(message, {
    status,
    headers: {
      ...CORS_HEADERS,
      "Content-Type": "text/plain; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}

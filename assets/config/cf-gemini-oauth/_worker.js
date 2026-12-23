/**
 * Gemini OAuth 多账号网关（Cloudflare Worker）
 *
 * 对 CLIProxyAPI 暴露 Gemini 原生接口（base-url 直接指向本 worker）：
 *   GET  /v1beta/models
 *   POST /v1beta/models/{model}:generateContent
 *   POST /v1beta/models/{model}:streamGenerateContent?alt=sse
 *   POST /v1beta/models/{model}:countTokens
 *
 * 账号只从 OAUTH_ACCOUNTS 加载，不回写；运行期状态（access token / project id /
 * 冷却 / 轮询游标）放 OAUTH_KV（未绑定时依次退化为 OAUTH_STATE Durable Object、isolate 内存）。
 *
 * 环境变量：
 *   ACCESS_KEY          客户端 x-goog-api-key（多个用逗号分隔；不填则不校验）
 *   OAUTH_ACCOUNTS      账号 JSON 数组：[{"refresh_token":"...","project_id":"..."}]
 *                       project_id 可省略，首次请求自动发现
 *   OAUTH_CLIENT_ID     Antigravity OAuth client id（必填）
 *   OAUTH_CLIENT_SECRET Antigravity OAuth client secret（必填）
 *   PROXY_HOST          允许的域名（多个用逗号分隔；不填或 * 则不校验）
 *
 * 绑定：
 *   OAUTH_KV    KV namespace（推荐），持久化轮询游标/冷却/token 缓存
 *   OAUTH_STATE Durable Object（OAuthState，可选，无 KV 权限时的持久化后备）
 *   US_EGRESS   Durable Object（UsEgress，可选），上游请求固定到美国出口
 */

const CODE_ASSIST_BASE = "https://daily-cloudcode-pa.googleapis.com/v1internal";
const OAUTH_TOKEN_URL = "https://oauth2.googleapis.com/token";
const ANTIGRAVITY_USER_AGENT =
  "antigravity/hub/2.40.0 (aidev_client; os_type=darwin; arch=arm64; cl=1042482837)";
const ALLOWED_UPSTREAM_ORIGINS = [
  "https://oauth2.googleapis.com",
  "https://cloudcode-pa.googleapis.com",
  "https://daily-cloudcode-pa.googleapis.com",
];

const OAUTH_MODELS = [
  { id: "gemini-3.1-pro-preview", name: "Gemini 3.1 Pro Preview (OAuth)", context: 1048576, output: 65536 },
  { id: "gemini-3.8-flash", name: "Gemini 3.8 Flash (OAuth)", context: 1048576, output: 65536 },
  { id: "gemini-3.5-flash", name: "Gemini 3.5 Flash (OAuth)", context: 1048576, output: 65536 },
  { id: "gemini-3.1-flash-lite", name: "Gemini 3.1 Flash Lite (OAuth)", context: 1048576, output: 65536 },
  { id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash Lite (OAuth)", context: 1048576, output: 65536 },
  { id: "gemini-3-pro-preview", name: "Gemini 3 Pro Preview (OAuth)", context: 1048576, output: 65536 },
  { id: "gemini-3-flash-preview", name: "Gemini 3 Flash Preview (OAuth)", context: 1048576, output: 65536 },
  { id: "gemini-2.5-pro", name: "Gemini 2.5 Pro (OAuth)", context: 1048576, output: 65536 },
  { id: "gemini-2.5-flash", name: "Gemini 2.5 Flash (OAuth)", context: 1048576, output: 65536 },
  { id: "gemini-2.5-flash-lite", name: "Gemini 2.5 Flash Lite (OAuth)", context: 1048576, output: 65536 },
];

const CORS_HEADERS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
  "Access-Control-Allow-Headers": [
    "Content-Type",
    "Accept",
    "Authorization",
    "x-api-key",
    "x-goog-api-key",
    "x-goog-api-client",
    "x-proxy-token",
  ].join(", "),
  "Access-Control-Max-Age": "86400",
};

const DROP_RESPONSE_HEADERS = new Set([
  "content-encoding",
  "content-length",
  "transfer-encoding",
  "connection",
]);

const memoryStore = new Map();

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

    const authError = checkAuth(request, url, env);
    if (authError) return fail(authError, 401);

    if (url.pathname === "/v1beta/models" && request.method === "GET") {
      return json({ models: listModels() });
    }

    const match = url.pathname.match(
      /^\/v1beta\/models\/(.+):(generateContent|streamGenerateContent|countTokens)$/
    );
    if (!match) return fail("Not found", 404);
    if (request.method !== "POST") return fail("Method not allowed", 405);

    const model = decodeURIComponent(match[1]).replace(/^models\//, "");
    const action = match[2];

    let body;
    try {
      body = JSON.parse(await request.text());
    } catch {
      return fail("Invalid JSON body", 400);
    }

    try {
      return await withPool(env, async ({ token, project }) => {
        if (action === "countTokens") {
          const upstream = await codeAssistFetch(
            env,
            "countTokens",
            { request: { model: `models/${model}`, contents: body.contents } },
            token
          );
          if (!upstream.ok) return proxyResponse(upstream);
          return json(await upstream.json());
        }

        const wrapper = { model, project, request: body };

        if (action === "streamGenerateContent") {
          const upstream = await codeAssistFetch(
            env,
            "streamGenerateContent",
            wrapper,
            token,
            "?alt=sse"
          );
          if (!upstream.ok) return proxyResponse(upstream);
          return sseResponse(unwrapSse(upstream.body));
        }

        const upstream = await codeAssistFetch(env, "generateContent", wrapper, token);
        if (!upstream.ok) return proxyResponse(upstream);
        const data = await upstream.json();
        return json(
          data && typeof data === "object" && "response" in data ? data.response : data
        );
      });
    } catch (error) {
      return fail(`Bad gateway: ${error?.message || "OAuth upstream failed"}`, 502);
    }
  },
};

function healthResponse(env) {
  return json({
    ok: true,
    service: "gemini-oauth-gateway",
    accounts: oauthAccounts(env).length,
    auth_required: Boolean((env.ACCESS_KEY || "").trim()),
    state_bound: Boolean(env.OAUTH_STATE),
    kv_bound: Boolean(env.OAUTH_KV),
    us_egress: Boolean(env.US_EGRESS),
    models: OAUTH_MODELS.map((m) => m.id),
  });
}

function listModels() {
  return OAUTH_MODELS.map((m) => ({
    name: `models/${m.id}`,
    displayName: m.name,
    supportedGenerationMethods: ["generateContent", "countTokens"],
    inputTokenLimit: m.context,
    outputTokenLimit: m.output,
  }));
}

/* ------------------------------------------------------------------ */
/* 多账号池                                                            */
/* ------------------------------------------------------------------ */

function oauthAccounts(env) {
  const raw = String(env.OAUTH_ACCOUNTS || "").trim();
  if (!raw) return [];

  let list = [];
  try {
    const parsed = JSON.parse(raw);
    if (Array.isArray(parsed)) list = parsed;
  } catch {
    list = raw.split(/[\s,;]+/).filter(Boolean).map((token) => ({ refresh_token: token }));
  }

  const seen = new Set();
  const accounts = [];
  for (const item of list) {
    const refreshToken = typeof item === "string" ? item : item?.refresh_token;
    if (!refreshToken || seen.has(refreshToken)) continue;
    seen.add(refreshToken);
    accounts.push({
      id: accountId(refreshToken),
      refresh_token: refreshToken,
      project_id: typeof item === "object" ? item?.project_id : undefined,
    });
  }
  return accounts;
}

function accountId(refreshToken) {
  let hash = 0x811c9dc5;
  for (let i = 0; i < refreshToken.length; i++) {
    hash ^= refreshToken.charCodeAt(i);
    hash = Math.imul(hash, 0x01000193);
  }
  return `${(hash >>> 0).toString(16)}-${refreshToken.length}`;
}

async function accountOrder(env) {
  const accounts = oauthAccounts(env);
  if (!accounts.length) return [];

  let cursor = Number(await kvGet(env, "cursor")) || 0;
  if (!Number.isFinite(cursor) || cursor < 0 || cursor >= accounts.length) cursor = 0;
  await kvPut(env, "cursor", String((cursor + 1) % accounts.length));

  const now = Date.now();
  const ordered = [];
  for (let offset = 0; offset < accounts.length; offset++) {
    const index = (cursor + offset) % accounts.length;
    const account = accounts[index];
    const until = Number(await kvGet(env, `cd:${account.id}`)) || 0;
    ordered.push({ account, until });
  }

  ordered.sort((a, b) => {
    const aCooling = a.until > now ? 1 : 0;
    const bCooling = b.until > now ? 1 : 0;
    if (aCooling !== bCooling) return aCooling - bCooling;
    if (aCooling && bCooling) return a.until - b.until;
    return 0;
  });
  return ordered;
}

function cooldownMs(status) {
  if (status === 429) return 60_000;
  if (status === 401 || status === 403 || status === 400) return 300_000;
  return 15_000;
}

async function markCooldown(env, id, status) {
  const ms = cooldownMs(status);
  await kvPut(env, `cd:${id}`, String(Date.now() + ms), Math.ceil(ms / 1000) + 5);
}

async function clearCooldown(env, id) {
  await kvDelete(env, `cd:${id}`);
}

/* ------------------------------------------------------------------ */
/* Token / 项目发现                                                    */
/* ------------------------------------------------------------------ */

async function getAccessToken(env, account) {
  const cacheKey = `tok:${account.id}`;
  const cached = await kvGet(env, cacheKey);
  if (cached) {
    try {
      const parsed = JSON.parse(cached);
      if (parsed.access_token && parsed.expiry - Date.now() > 60_000) {
        return parsed.access_token;
      }
    } catch {}
  }

  if (!env.OAUTH_CLIENT_ID || !env.OAUTH_CLIENT_SECRET) {
    throw statusError("OAUTH_CLIENT_ID and OAUTH_CLIENT_SECRET are not configured", 500);
  }
  const form = new URLSearchParams({
    client_id: env.OAUTH_CLIENT_ID,
    client_secret: env.OAUTH_CLIENT_SECRET,
    refresh_token: account.refresh_token,
    grant_type: "refresh_token",
  });

  const response = await upstreamFetch(env, OAUTH_TOKEN_URL, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: form.toString(),
  });

  if (!response.ok) {
    const detail = (await response.text()).slice(0, 300);
    throw statusError(`token refresh failed (${response.status}): ${detail}`, response.status);
  }

  const data = await response.json();
  if (!data.access_token) {
    throw statusError("token refresh returned no access_token", 500);
  }

  const expiry = Date.now() + (Number(data.expires_in) || 3600) * 1000;
  const ttl = Math.max(60, Math.floor((expiry - Date.now()) / 1000) - 300);
  await kvPut(
    env,
    cacheKey,
    JSON.stringify({ access_token: data.access_token, expiry }),
    ttl
  );
  return data.access_token;
}

async function getProjectId(env, account, token) {
  if (account.project_id) return account.project_id;

  const cacheKey = `proj:${account.id}`;
  const cached = await kvGet(env, cacheKey);
  if (cached) return cached;

  const metadata = { ideType: "ANTIGRAVITY" };

  const loadResponse = await codeAssistFetch(
    env,
    "loadCodeAssist",
    { metadata, mode: "FULL_ELIGIBILITY_CHECK" },
    token
  );
  if (!loadResponse.ok) {
    const detail = (await loadResponse.text()).slice(0, 300);
    throw statusError(`loadCodeAssist failed (${loadResponse.status}): ${detail}`, loadResponse.status);
  }
  const load = await loadResponse.json();
  const loadedProject =
    typeof load.cloudaicompanionProject === "string"
      ? load.cloudaicompanionProject
      : load.cloudaicompanionProject?.id;

  let project = loadedProject;

  if (!project) {
    const tiers = Array.isArray(load.allowedTiers) ? load.allowedTiers : [];
    const tier = tiers.find((item) => item?.isDefault) || tiers[0] || { id: "free-tier" };
    const tierId = tier.id || "free-tier";
    const onboardPayload = { tierId, metadata };

    const onboardResponse = await codeAssistFetch(env, "onboardUser", onboardPayload, token);
    if (!onboardResponse.ok) {
      throw statusError(`onboardUser failed (${onboardResponse.status})`, onboardResponse.status);
    }
    let operation = await onboardResponse.json();

    for (let attempt = 0; attempt < 6 && !operation.done && operation.name; attempt++) {
      await new Promise((resolve) => setTimeout(resolve, 1000));
      const poll = await upstreamFetch(env, `${CODE_ASSIST_BASE}/${operation.name}`, {
        method: "GET",
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json",
          "User-Agent": ANTIGRAVITY_USER_AGENT,
        },
      });
      if (!poll.ok) break;
      operation = await poll.json();
    }

    const onboarded = operation?.response?.cloudaicompanionProject;
    project = typeof onboarded === "string" ? onboarded : onboarded?.id;
  }

  if (!project) {
    const reasons = Array.isArray(load.ineligibleTiers)
      ? load.ineligibleTiers.map((item) => `${item?.tierId || "?"}:${item?.reasonCode || "?"}`).join(",")
      : "";
    throw statusError(`project discovery failed${reasons ? ` (${reasons})` : ""}`, 500);
  }

  await kvPut(env, cacheKey, project, 86400);
  return project;
}

async function withPool(env, handler) {
  const ordered = await accountOrder(env);
  if (!ordered.length) return fail("No OAuth accounts configured", 500);

  let lastResponse = null;
  let lastError = null;

  for (const { account } of ordered) {
    try {
      const token = await getAccessToken(env, account);
      const project = await getProjectId(env, account, token);
      const response = await handler({ token, project });

      if (shouldRetry(response.status)) {
        await markCooldown(env, account.id, response.status);
        lastResponse = await rewriteError(response);
        continue;
      }

      await clearCooldown(env, account.id);
      return response;
    } catch (error) {
      lastError = error;
      await markCooldown(env, account.id, error?.status || 500);
    }
  }

  if (lastResponse) return lastResponse;
  return fail(`Bad gateway: ${lastError?.message || "OAuth upstream failed"}`, 502);
}

function shouldRetry(status) {
  return status === 401 || status === 403 || status === 429 || status >= 500;
}

async function rewriteError(response) {
  const text = await response.text();
  return new Response(text, {
    status: response.status,
    headers: {
      ...CORS_HEADERS,
      "Content-Type": response.headers.get("Content-Type") || "application/json",
      "Cache-Control": "no-store",
    },
  });
}

async function codeAssistFetch(env, method, payload, token, search = "") {
  return upstreamFetch(env, `${CODE_ASSIST_BASE}:${method}${search}`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${token}`,
      "User-Agent": ANTIGRAVITY_USER_AGENT,
    },
    body: JSON.stringify(payload),
  });
}

function statusError(message, status) {
  const error = new Error(message);
  error.status = status;
  return error;
}

/* ------------------------------------------------------------------ */
/* 响应转换                                                            */
/* ------------------------------------------------------------------ */

function unwrapSse(upstreamBody) {
  const decoder = new TextDecoder();
  const encoder = new TextEncoder();
  let buffer = "";
  let dataLines = [];

  const flush = (controller) => {
    if (!dataLines.length) return;
    const payload = dataLines.join("\n").trim();
    dataLines = [];
    if (!payload) return;

    let output = payload;
    try {
      const parsed = JSON.parse(payload);
      if (parsed && typeof parsed === "object" && "response" in parsed) {
        output = JSON.stringify(parsed.response);
      }
    } catch {}

    controller.enqueue(encoder.encode(`data: ${output}\n\n`));
  };

  return upstreamBody.pipeThrough(
    new TransformStream({
      transform(chunk, controller) {
        buffer += decoder.decode(chunk, { stream: true });
        const lines = buffer.split("\n");
        buffer = lines.pop() || "";
        for (const rawLine of lines) {
          const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
          if (line === "") {
            flush(controller);
          } else if (line.startsWith("data:")) {
            dataLines.push(line.slice(5).trimStart());
          }
        }
      },
      flush(controller) {
        buffer += decoder.decode();
        if (buffer) {
          const line = buffer.endsWith("\r") ? buffer.slice(0, -1) : buffer;
          if (line.startsWith("data:")) dataLines.push(line.slice(5).trimStart());
        }
        if (dataLines.length) flush(controller);
      },
    })
  );
}

function sseResponse(body) {
  return new Response(body, {
    status: 200,
    headers: {
      ...CORS_HEADERS,
      "Content-Type": "text/event-stream",
      "Cache-Control": "no-store",
    },
  });
}

function proxyResponse(upstreamResponse) {
  const headers = new Headers();
  for (const [name, value] of upstreamResponse.headers) {
    if (!DROP_RESPONSE_HEADERS.has(name.toLowerCase())) {
      headers.set(name, value);
    }
  }
  for (const [name, value] of Object.entries(CORS_HEADERS)) {
    headers.set(name, value);
  }
  headers.set("Cache-Control", "no-store");

  return new Response(upstreamResponse.body, {
    status: upstreamResponse.status,
    statusText: upstreamResponse.statusText,
    headers,
  });
}

/* ------------------------------------------------------------------ */
/* KV / 上游 / 鉴权                                                    */
/* ------------------------------------------------------------------ */

async function kvGet(env, key) {
  if (env.OAUTH_KV) {
    try {
      return await env.OAUTH_KV.get(key);
    } catch {}
  }
  if (env.OAUTH_STATE) {
    try {
      const response = await stateFetch(env, { action: "get", key });
      if (response.ok) return (await response.json()).value ?? null;
    } catch {}
  }
  return memoryStore.has(key) ? memoryStore.get(key) : null;
}

async function kvPut(env, key, value, ttl) {
  if (env.OAUTH_KV) {
    try {
      if (ttl) {
        await env.OAUTH_KV.put(key, value, { expirationTtl: Math.max(60, ttl) });
      } else {
        await env.OAUTH_KV.put(key, value);
      }
      return;
    } catch {}
  }
  if (env.OAUTH_STATE) {
    try {
      const response = await stateFetch(env, { action: "put", key, value });
      if (response.ok) return;
    } catch {}
  }
  memoryStore.set(key, value);
}

async function kvDelete(env, key) {
  if (env.OAUTH_KV) {
    try {
      await env.OAUTH_KV.delete(key);
      return;
    } catch {}
  }
  if (env.OAUTH_STATE) {
    try {
      const response = await stateFetch(env, { action: "delete", key });
      if (response.ok) return;
    } catch {}
  }
  memoryStore.delete(key);
}

async function stateFetch(env, payload) {
  const namespace = env.OAUTH_STATE;
  const stub = namespace.get(namespace.idFromName("pool"));
  return stub.fetch("https://oauth-state/", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
}

async function upstreamFetch(env, url, init) {
  const namespace = env.US_EGRESS;
  if (!namespace) return fetch(url, init);

  const id = namespace.idFromName("us");
  const stub = namespace.get(id, { locationHint: "wnam" });
  return stub.fetch(new Request(url, init));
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

function checkAuth(request, url, env) {
  const raw = (env.ACCESS_KEY || "").trim();
  if (!raw) return null;

  const allowed = raw
    .split(",")
    .map((k) => k.trim())
    .filter(Boolean);

  return allowed.includes(extractKey(request, url)) ? null : "Unauthorized";
}

function extractKey(request, url) {
  const authorization = request.headers.get("Authorization") || "";
  const bearer = authorization.match(/^Bearer\s+(.+)$/i);

  return (
    url.searchParams.get("key") ||
    request.headers.get("x-goog-api-key") ||
    request.headers.get("x-api-key") ||
    (bearer ? bearer[1].trim() : "")
  );
}

export class OAuthState {
  constructor(state) {
    this.storage = state.storage;
  }

  async fetch(request) {
    let payload;
    try {
      payload = await request.json();
    } catch {
      return fail("Invalid JSON", 400);
    }

    const { action, key, value } = payload || {};
    if (typeof key !== "string" || !key) return fail("Missing key", 400);

    if (action === "get") {
      return json({ value: (await this.storage.get(key)) ?? null });
    }
    if (action === "put") {
      await this.storage.put(key, value);
      return json({ ok: true });
    }
    if (action === "delete") {
      await this.storage.delete(key);
      return json({ ok: true });
    }
    return fail("Unknown action", 400);
  }
}

export class UsEgress {
  constructor(state, env) {
    this.env = env;
  }

  async fetch(request) {
    const target = new URL(request.url);
    if (!ALLOWED_UPSTREAM_ORIGINS.includes(target.origin)) {
      return fail("Forbidden upstream origin", 403);
    }
    return fetch(request);
  }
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

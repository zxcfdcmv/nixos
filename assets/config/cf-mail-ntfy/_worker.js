/**
 * 邮件转发通知：Cloudflare Email Routing -> ntfy.sh
 *
 * 环境变量：
 *   NTFY_TOPIC    目标 topic，必填
 *   NTFY_SERVER   默认 https://ntfy.sh
 *   NTFY_TOKEN    可选，Bearer token
 *
 * 收件人本地部分必须是 notify。
 * 只发布主题和纯文本摘要，不转发附件和完整正文。
 */

const SHARED_LOCAL = "notify";
const MAX_RAW_BYTES = 2 * 1024 * 1024;
const MAX_TITLE_CHARS = 180;
const MAX_SUMMARY_CHARS = 600;

export default {
  async email(message, env) {
    const topic = (env.NTFY_TOPIC || "").trim();
    if (!topic) {
      console.error("NTFY_TOPIC is not configured");
      return;
    }

    if (!isSharedRecipient(message.to)) {
      console.warn(`Ignoring mail for unsupported recipient: ${message.to}`);
      return;
    }

    let raw;
    try {
      raw = await readLimited(message.raw, MAX_RAW_BYTES);
    } catch (error) {
      console.error("Failed to read raw email", error);
      return;
    }

    const mail = parseEmail(raw);
    const title = truncate(mail.subject || "(无主题)", MAX_TITLE_CHARS);
    const sender = truncate(mail.from || "未知发件人", 180);
    const messageText = [sender, mail.summary].filter(Boolean).join("\n");

    const payload = {
      topic,
      title,
      message: messageText,
      tags: ["email"],
      priority: 3,
    };
    if (mail.messageId) {
      payload.click = `himalaya://open?mid=${base64url(mail.messageId)}`;
    }

    const server = (env.NTFY_SERVER || "https://ntfy.sh").replace(/\/+$/, "");
    const headers = { "Content-Type": "application/json" };
    if (env.NTFY_TOKEN) headers.Authorization = `Bearer ${env.NTFY_TOKEN}`;

    try {
      const response = await fetch(server, {
        method: "POST",
        headers,
        body: JSON.stringify(payload),
      });
      if (!response.ok) {
        console.error(`ntfy publish failed: ${response.status} ${await response.text()}`);
      }
    } catch (error) {
      console.error("ntfy publish failed", error);
    }
  },
};

function isSharedRecipient(recipient) {
  const address = String(recipient || "").trim().toLowerCase();
  const at = address.lastIndexOf("@");
  if (at <= 0) return false;
  return address.slice(0, at) === SHARED_LOCAL;
}

async function readLimited(stream, limit) {
  const reader = stream.getReader();
  const chunks = [];
  let total = 0;
  try {
    while (total < limit) {
      const { done, value } = await reader.read();
      if (done) break;
      const remaining = limit - total;
      const chunk = value.length > remaining ? value.subarray(0, remaining) : value;
      chunks.push(chunk);
      total += chunk.length;
    }
  } finally {
    try {
      await reader.cancel();
    } catch {
      // Stream may already be closed.
    }
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.length;
  }
  return out;
}

function bytesToBinary(bytes) {
  let out = "";
  const step = 0x8000;
  for (let i = 0; i < bytes.length; i += step) {
    out += String.fromCharCode.apply(null, bytes.subarray(i, i + step));
  }
  return out;
}

function binaryToBytes(binary) {
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i) & 0xff;
  return out;
}

function decodeBytes(bytes, charset) {
  try {
    return new TextDecoder((charset || "utf-8").trim().toLowerCase()).decode(bytes);
  } catch {
    return new TextDecoder("utf-8").decode(bytes);
  }
}

function truncate(text, max) {
  const clean = String(text || "").replace(/\s+/g, " ").trim();
  if (clean.length <= max) return clean;
  return clean.slice(0, max - 1).trimEnd() + "…";
}

function base64url(text) {
  const bytes = new TextEncoder().encode(text);
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function splitHeaderBody(binary) {
  let index = binary.indexOf("\r\n\r\n");
  let separatorLength = 4;
  if (index === -1) {
    index = binary.indexOf("\n\n");
    separatorLength = 2;
  }
  if (index === -1) return { header: binary, body: "" };
  return {
    header: binary.slice(0, index),
    body: binary.slice(index + separatorLength),
  };
}

function parseHeaders(headerBinary) {
  const unfolded = headerBinary.replace(/\r?\n[ \t]+/g, " ");
  const headers = new Map();
  for (const line of unfolded.split(/\r?\n/)) {
    const colon = line.indexOf(":");
    if (colon <= 0) continue;
    const name = line.slice(0, colon).trim().toLowerCase();
    const rawValue = line.slice(colon + 1).trim();
    const value = decodeHeaderValue(rawValue);
    if (!headers.has(name)) headers.set(name, value);
  }
  return headers;
}

function decodeHeaderValue(binaryValue) {
  const bytes = binaryToBytes(binaryValue);
  const text = decodeBytes(bytes, "utf-8");
  return decodeEncodedWords(text);
}

function decodeEncodedWords(text) {
  return text.replace(
    /=\?([^?]+)\?([bBqQ])\?([^?]*)\?=(?:\s+(?==\?))?/g,
    (match, charset, encoding, payload) => {
      try {
        let bytes;
        if (encoding.toLowerCase() === "b") {
          const binary = atob(payload.replace(/\s+/g, ""));
          bytes = binaryToBytes(binary);
        } else {
          const binary = payload
            .replace(/_/g, " ")
            .replace(/=([0-9a-fA-F]{2})/g, (_, hex) =>
              String.fromCharCode(parseInt(hex, 16)),
            );
          bytes = binaryToBytes(binary);
        }
        return decodeBytes(bytes, charset);
      } catch {
        return match;
      }
    },
  );
}

function parseContentType(value) {
  const [type, ...rest] = String(value || "text/plain").split(";");
  const params = {};
  for (const item of rest) {
    const eq = item.indexOf("=");
    if (eq <= 0) continue;
    const key = item.slice(0, eq).trim().toLowerCase();
    let val = item.slice(eq + 1).trim();
    if (val.startsWith('"') && val.endsWith('"')) val = val.slice(1, -1);
    params[key] = val;
  }
  return { type: type.trim().toLowerCase(), params };
}

function decodeTransfer(binary, encoding) {
  const cte = String(encoding || "").trim().toLowerCase();
  if (cte === "base64") {
    try {
      return bytesToBinary(atob(binary.replace(/[^a-zA-Z0-9+/=]/g, "")));
    } catch {
      return binary;
    }
  }
  if (cte === "quoted-printable") {
    const input = binary.replace(/=\r?\n/g, "");
    let binaryOut = "";
    for (let i = 0; i < input.length; i++) {
      if (input[i] === "=" && /^[0-9a-fA-F]{2}$/.test(input.slice(i + 1, i + 3))) {
        binaryOut += String.fromCharCode(parseInt(input.slice(i + 1, i + 3), 16));
        i += 2;
      } else {
        binaryOut += input[i];
      }
    }
    return binaryOut;
  }
  return binary;
}

function stripHtml(html) {
  return html
    .replace(/<(script|style)[^>]*>[\s\S]*?<\/\1>/gi, " ")
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<\/(p|div|tr|li|h[1-6])>/gi, "\n")
    .replace(/<[^>]+>/g, " ")
    .replace(/&nbsp;/gi, " ")
    .replace(/&amp;/gi, "&")
    .replace(/&lt;/gi, "<")
    .replace(/&gt;/gi, ">")
    .replace(/&quot;/gi, '"')
    .replace(/&#39;|&apos;/gi, "'")
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
    .replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCodePoint(parseInt(n, 16)));
}

function collectText(headers, body) {
  const contentType = parseContentType(headers.get("content-type"));
  const disposition = String(headers.get("content-disposition") || "").toLowerCase();
  if (disposition.startsWith("attachment")) return { plain: [], html: [] };

  if (contentType.type.startsWith("multipart/")) {
    const boundary = contentType.params.boundary;
    if (!boundary) return { plain: [], html: [] };
    const plain = [];
    const html = [];
    const delimiter = `--${boundary}`;
    let cursor = body.indexOf(delimiter);
    while (cursor !== -1) {
      const start = cursor + delimiter.length;
      if (body.startsWith("--", start)) break;
      const next = body.indexOf(delimiter, start);
      const end = next === -1 ? body.length : next;
      let part = body.slice(start, end);
      part = part.replace(/^\r?\n/, "").replace(/\r?\n$/, "");
      const split = splitHeaderBody(part);
      const partHeaders = parseHeaders(split.header);
      const nested = collectText(partHeaders, split.body);
      plain.push(...nested.plain);
      html.push(...nested.html);
      if (next === -1) break;
      cursor = next;
    }
    return { plain, html };
  }

  if (contentType.type === "text/plain" || contentType.type === "text/html") {
    const decoded = decodeTransfer(body, headers.get("content-transfer-encoding"));
    const text = decodeBytes(binaryToBytes(decoded), contentType.params.charset);
    if (contentType.type === "text/plain") return { plain: [text], html: [] };
    return { plain: [], html: [stripHtml(text)] };
  }

  return { plain: [], html: [] };
}

function parseEmail(rawBytes) {
  const binary = bytesToBinary(rawBytes);
  const split = splitHeaderBody(binary);
  const headers = parseHeaders(split.header);
  const text = collectText(headers, split.body);
  const plain = text.plain.find((part) => part.trim());
  const html = text.html.find((part) => part.trim());
  const summary = truncate(plain || html || "", MAX_SUMMARY_CHARS);
  return {
    from: headers.get("from") || "",
    subject: headers.get("subject") || "",
    summary,
    messageId: (headers.get("message-id") || "").trim().replace(/^<|>$/g, ""),
  };
}

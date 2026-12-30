import { PAIR_SECONDS, equal } from "./session.js";
import { confirm, expired, page } from "./phone.js";
export { Pairing } from "./session.js";

const ISSUER = "https://mcp.victronenergy.com";
const CALLBACK = "/oauth/callback";
const token = value => typeof value === "string" && /^[A-Za-z0-9_-]{43}$/.test(value);
const b64 = bytes => btoa(String.fromCharCode(...bytes))
  .replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
const random = () => b64(crypto.getRandomValues(new Uint8Array(32)));
const hash = async value => b64(new Uint8Array(
  await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value))));
const json = (status, data) => Response.json(data, { status });
const invalid = () => json(400, { error: "invalid_request" });
const redirect = (location, cookie) => new Response(null, { status: 303,
  headers: cookie ? { Location: location, "Set-Cookie": cookie } : { Location: location } });

// Bound the stream too. Transfer-Encoding need not include Content-Length.
async function body(request, type) {
  const mime = request.headers.get("content-type")?.split(";")[0].trim().toLowerCase();
  if (mime !== type || !request.body || Number(request.headers.get("content-length")) > 2048) return null;
  const stream = request.body.getReader();
  const decoder = new TextDecoder("utf-8", { fatal: true });
  try {
    let size = 0, text = "";
    for (;;) {
      const { done, value } = await stream.read();
      if (done) break;
      if ((size += value.byteLength) > 2048) {
        await stream.cancel();
        return null;
      }
      text += decoder.decode(value, { stream: true });
    }
    text += decoder.decode();
    return type === "application/json" ? JSON.parse(text) : new URLSearchParams(text);
  } catch {
    return null;
  }
}

async function reader(request, env, { origin, pathname }) {
  const data = await body(request, "application/json");
  if (!data || typeof data !== "object" || Array.isArray(data)) return invalid();
  if (pathname === "/pair") {
    const { client_id, code_challenge, poll_challenge } = data;
    if (Object.keys(data).length !== 3 || !token(code_challenge) || !token(poll_challenge)
      || code_challenge === poll_challenge) return invalid();
    if (client_id !== env.CLIENT_ID) return json(409, { error: "client_mismatch" });
    const id = random();
    const match = await env.PAIRS.getByName(id).create(origin, client_id, code_challenge, poll_challenge);
    return json(201, { id, phone_url: origin + "/p/" + id, expires_in: PAIR_SECONDS, match_code: match });
  }
  const { id, poll_secret } = data;
  if (Object.keys(data).length !== 2 || !token(id) || !token(poll_secret)) return invalid();
  const proof = await hash(poll_secret);
  const { status, code } = await env.PAIRS.getByName(id).read(origin, proof, pathname === "/cancel");
  if (status === 204) return new Response(null, { status });
  if (status === 200) return json(200, { code });
  if (status === 202) return json(202, { status: "pending" });
  return json(status, { error: ({ 401: "invalid_proof", 403: "denied", 410: "expired" })[status] });
}

function cookie(id, value) {
  return `__Host-victronink-${id}=${value}; Secure; HttpOnly; SameSite=Lax; Path=/; Max-Age=${value ? PAIR_SECONDS : 0}`;
}

function browserSecret(request, id) {
  const key = "__Host-victronink-" + id + "=";
  const value = request.headers.get("cookie")?.split(/;\s*/).find(c => c.startsWith(key))?.slice(key.length);
  return token(value) ? value : null;
}

async function phone(request, env, origin, id) {
  const pair = env.PAIRS.getByName(id);
  if (request.method === "GET") {
    const match = await pair.preview(origin);
    if (!match) return expired();
    // A second scan in this browser must not invalidate the first confirmation form.
    const csrf = browserSecret(request, id) || random();
    return confirm(match, csrf, cookie(id, csrf));
  }
  const form = await body(request, "application/x-www-form-urlencoded");
  const secret = browserSecret(request, id);
  const csrf = form?.get("csrf");
  if (!secret || !token(csrf) || form.size !== 1 || !equal(secret, csrf)) return expired();
  const state = id + "." + random();
  const challenge = await pair.start(origin, await hash(secret), await hash(state));
  if (!challenge) return expired();
  const auth = new URL(ISSUER + "/authorize");
  auth.search = new URLSearchParams({
    client_id: env.CLIENT_ID, redirect_uri: env.PAIRING_ORIGIN + CALLBACK, response_type: "code",
    resource: ISSUER + "/mcp", scope: "vrm:read", code_challenge: challenge,
    code_challenge_method: "S256", state,
  });
  return redirect(auth.href);
}

async function callback(request, env, { origin, searchParams: p }) {
  // State selects the object. A second independent secret binds it to the
  // browser which submitted the form, including on denied authorizations.
  const state = p.get("state");
  if (p.getAll("state").length !== 1 || !/^[A-Za-z0-9_-]{43}\.[A-Za-z0-9_-]{43}$/.test(state)
    || p.getAll("iss").length > 1 || (p.has("iss") && p.get("iss") !== ISSUER)
    || p.getAll("scope").length > 1 || (p.has("scope") && p.get("scope") !== "vrm:read")
    || p.getAll("code").length + p.getAll("error").length !== 1) return expired();
  const code = p.get("code");
  if (code !== null ? !/^[!-~]{1,4096}$/.test(code) : !p.get("error")) return expired();
  const id = state.split(".")[0];
  const secret = browserSecret(request, id);
  if (!secret) return expired();
  const ok = await env.PAIRS.getByName(id).finish(origin, await hash(secret), await hash(state), code);
  if (!ok) return expired();
  // Keep the code off the final screen and out of the visible address bar.
  return redirect(origin + (code ? "/complete" : "/denied"), cookie(id, ""));
}

async function route(request, env) {
  if (request.url.length > 8192) return invalid();
  const url = new URL(request.url);
  if (url.protocol !== "https:") return invalid();
  const path = url.pathname, method = request.method;
  if (path !== CALLBACK && url.search) return invalid();
  const ready = typeof env.CLIENT_ID === "string" && /^[!-~]{1,256}$/.test(env.CLIENT_ID)
    && typeof env.PAIRING_ORIGIN === "string" && /^https:\/\/[a-z0-9.-]+$/.test(env.PAIRING_ORIGIN);
  if (method === "GET") {
    if (path === "/health") return json(200, { ready });
    if (path === "/") return page("Connect your reader", "<p>Open Victronink on your Xteink and scan the QR code to get started.</p>");
    if (path === "/complete") return page("Check your Xteink", "<p>Return to your reader to finish connecting. You can close this page.</p>");
    if (path === "/denied") return page("Access wasn’t granted", "<p>To try again, scan a new QR code on your reader.</p>");
  }
  if (!ready) return json(503, { error: "not_configured" });
  // Cloudflare previews have independent hostnames and storage. Only start a
  // pairing on the host registered with Victron. Never forward codes or polls.
  if (method === "POST" && path === "/pair" && url.origin !== env.PAIRING_ORIGIN) {
    return new Response(null, { status: 307, headers: { Location: env.PAIRING_ORIGIN + "/pair" } });
  }
  const limit = path === "/pair" ? env.STARTS : env.REQUESTS;
  const ip = request.headers.get("CF-Connecting-IP") || "unknown";
  if (!(await limit.limit({ key: ip })).success) {
    const result = json(429, { error: "slow_down" });
    result.headers.set("Retry-After", "60");
    return result;
  }
  if (method === "POST" && ["/pair", "/poll", "/cancel"].includes(path)) return reader(request, env, url);
  if (method === "GET" && path === CALLBACK) return callback(request, env, url);
  if ((method === "GET" || method === "POST") && path.startsWith("/p/") && token(path.slice(3))) {
    return phone(request, env, url.origin, path.slice(3));
  }
  return json(404, { error: "not_found" });
}

export default {
  async fetch(request, env) {
    let response;
    try {
      response = await route(request, env);
    } catch {
      // Never log a request URL, body, cookie or provider error.
      response = json(503, { error: "temporarily_unavailable" });
    }
    const h = response.headers;
    h.set("Cache-Control", "no-store");
    h.set("Referrer-Policy", "no-referrer");
    h.set("X-Content-Type-Options", "nosniff");
    h.set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'");
    return response;
  },
};

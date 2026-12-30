import assert from "node:assert/strict";
import { randomBytes, createHash } from "node:crypto";
import { test } from "node:test";
import { worker } from "../support/local.js";

const ORIGIN = "https://victronink.example.test";
const ISSUER = "https://mcp.victronenergy.com";
const CLIENT = "reader-test";
const rand = () => randomBytes(32).toString("base64url");
const hash = s => createHash("sha256").update(s).digest("base64url");

function post(fetch, path, data) {
  return fetch(path, {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(data),
  });
}

async function pair(fetch) {
  const poll_secret = rand(), verifier = rand();
  const code_challenge = hash(verifier);
  const request = { code_challenge, poll_challenge: hash(poll_secret), client_id: CLIENT };
  const started = await post(fetch, "/pair", request);
  assert.equal(started.status, 201);
  const { id, phone_url, match_code, expires_in } = await started.json();
  assert.match(id, /^[a-zA-Z0-9_-]{43}$/);
  assert.equal(phone_url, ORIGIN + "/p/" + id);
  assert.match(match_code, /^\d{6}$/);
  assert.equal(expires_in, 600);
  const proof = { id, poll_secret };
  assert.equal((await post(fetch, "/poll", proof)).status, 202);
  const phone = await fetch(phone_url);
  assert.equal(phone.status, 200);
  assert.equal(phone.headers.get("cache-control"), "no-store");
  const cookie = phone.headers.get("set-cookie");
  assert.match(cookie, /Secure; HttpOnly; SameSite=Lax; Path=\//);
  const headers = { Cookie: cookie.split(";")[0], "Content-Type": "application/x-www-form-urlencoded" };
  const html = await phone.text();
  assert.ok(html.includes(match_code));
  const csrf = html.match(/name="csrf" value="(.*?)"/)[1];
  const confirm = (value = csrf) => fetch(phone_url, { method: "POST", headers, body: "csrf=" + value });
  return { id, phone_url, proof, headers, code_challenge, verifier, confirm };
}

async function login(fetch) {
  const p = await pair(fetch);
  const auth = await p.confirm();
  assert.equal(auth.status, 303);
  const dest = new URL(auth.headers.get("location"));
  assert.equal(dest.origin + dest.pathname, ISSUER + "/authorize");
  const params = dest.searchParams;
  const state = params.get("state");
  assert.deepEqual(Object.fromEntries(params), {
    client_id: CLIENT, redirect_uri: ORIGIN + "/oauth/callback", response_type: "code",
    resource: ISSUER + "/mcp", scope: "vrm:read", code_challenge: p.code_challenge,
    code_challenge_method: "S256", state,
  });
  assert.ok(!dest.href.includes(p.proof.poll_secret));
  assert.ok(!dest.href.includes(p.verifier));
  const callback = "/oauth/callback?state=" + state;
  return { ...p, callback };
}

test("a preview starts pairing on the registered host and never forwards an existing session", async t => {
  const fetch = worker(t);
  const preview = "https://changes.victronink.example.test";
  const start = await post(fetch, preview + "/pair", {
    client_id: CLIENT, code_challenge: rand(), poll_challenge: rand(),
  });
  assert.equal(start.status, 307);
  assert.equal(start.headers.get("location"), ORIGIN + "/pair");
  assert.equal(start.headers.get("set-cookie"), null);
  const { callback, headers, proof } = await login(fetch);
  const denied = callback + "&error=access_denied";
  for (const response of [
    await fetch(preview + denied, { headers }),
    await post(fetch, preview + "/poll", proof),
    await post(fetch, preview + "/cancel", proof),
  ]) {
    assert.equal(response.status, 410);
    assert.equal(response.headers.get("location"), null);
  }
  assert.equal((await fetch(denied, { headers })).status, 303);
  assert.equal((await post(fetch, "/poll", proof)).status, 403);
});

test("a real local SQLite object delivers one code to the reader and stops", async t => {
  const fetch = worker(t);
  const { callback, headers, proof } = await login(fetch);
  const url = callback + "&code=example%2Bcode&iss=" + encodeURIComponent(ISSUER);
  const ok = await fetch(url, { headers });
  assert.equal(ok.status, 303);
  assert.equal(ok.headers.get("location"), ORIGIN + "/complete");
  assert.equal(ok.headers.get("referrer-policy"), "no-referrer");
  assert.match(ok.headers.get("set-cookie"), /Max-Age=0/);
  assert.equal((await fetch(url, { headers })).status, 410);
  assert.equal((await post(fetch, "/poll", { ...proof, poll_secret: rand() })).status, 401);
  const results = await Promise.all([post(fetch, "/poll", proof), post(fetch, "/poll", proof)]);
  assert.deepEqual(results.map(r => r.status).sort(), [200, 410]);
  assert.deepEqual(await results.find(r => r.status === 200).json(), { code: "example+code" });
  assert.equal((await post(fetch, "/poll", proof)).status, 410);
});

test("a scanner preview cannot consume the QR, and the approval form is bound to one phone", async t => {
  const fetch = worker(t);
  const { confirm, phone_url, proof } = await pair(fetch);
  assert.equal((await fetch(phone_url)).status, 200);
  assert.equal((await confirm(rand())).status, 410);
  assert.equal((await confirm()).status, 303);
  assert.equal((await confirm()).status, 410);
  assert.equal((await fetch(phone_url)).status, 410);
  assert.equal((await post(fetch, "/poll", proof)).status, 202);
});

test("reopening a QR in the same browser keeps the first form usable only once", async t => {
  const fetch = worker(t);
  const { phone_url, headers, confirm } = await pair(fetch);
  const reopened = await fetch(phone_url, { headers: { Cookie: headers.Cookie } });
  assert.equal(reopened.status, 200);
  assert.equal(reopened.headers.get("set-cookie").split(";")[0], headers.Cookie);
  const other = await fetch(phone_url);
  assert.notEqual(other.headers.get("set-cookie").split(";")[0], headers.Cookie);
  assert.equal((await confirm()).status, 303);
  assert.equal((await confirm()).status, 410);
});

test("reject wrong state, issuer, browser, scope and ambiguous callbacks without burning the real QR", async t => {
  const fetch = worker(t);
  const a = await login(fetch), b = await login(fetch);
  const url = a.callback + "&code=valid";
  for (const path of [
    a.callback, a.callback + "&code=", a.callback + "&code=%00",
    a.callback.slice(0, -43) + rand() + "&code=bad",
    url + "&error=access_denied", url + "&state=two", url + "&code=two",
    url + "&iss=https://other.example.test", url + "&scope=vrm:write",
  ]) {
    assert.equal((await fetch(path, { headers: a.headers })).status, 410);
  }
  for (const headers of [b.headers, {}]) assert.equal((await fetch(url, { headers })).status, 410);
  const wrongOrigin = "https://other.example.test";
  assert.equal((await fetch(wrongOrigin + url, { headers: a.headers })).status, 410);
  assert.equal((await post(fetch, wrongOrigin + "/poll", a.proof)).status, 410);
  assert.equal((await post(fetch, "/poll", a.proof)).status, 202);
  assert.equal((await fetch(url, { headers: a.headers })).status, 303);
  assert.equal((await post(fetch, "/poll", b.proof)).status, 202);
  assert.deepEqual(await (await post(fetch, "/poll", a.proof)).json(), { code: "valid" });
});

test("a denied sign-in is final and provider error text is never returned", async t => {
  const fetch = worker(t);
  const { callback, headers, proof } = await login(fetch);
  const r = await fetch(callback + "&error=access_denied&error_description=private", { headers });
  assert.equal(r.status, 303);
  assert.equal(r.headers.get("location"), ORIGIN + "/denied");
  assert.equal(await r.text(), "");
  assert.equal((await fetch(callback + "&code=late", { headers })).status, 410);
  const denied = await post(fetch, "/poll", proof);
  assert.equal(denied.status, 403);
  assert.deepEqual(await denied.json(), { error: "denied" });
  assert.equal((await post(fetch, "/poll", proof)).status, 410);
});

test("the reader can cancel login before or after the callback", async t => {
  const fetch = worker(t);
  for (const approved of [false, true]) {
    const { headers, callback, proof } = await login(fetch);
    const url = callback + "&code=valid";
    assert.equal((await post(fetch, "/cancel", { ...proof, poll_secret: rand() })).status, 401);
    if (approved) assert.equal((await fetch(url, { headers })).status, 303);
    assert.equal((await post(fetch, "/cancel", proof)).status, 204);
    assert.equal((await post(fetch, "/poll", proof)).status, 410);
    assert.equal((await fetch(url, { headers })).status, 410);
  }
});

test("a first deployment can be checked but cannot create sessions without a public client ID", async t => {
  const fetch = worker(t, null);
  assert.deepEqual(await (await fetch("/health")).json(), { ready: false });
  assert.equal((await post(fetch, "/pair", {})).status, 503);
});

test("reject invalid requests and active attempts to change the client, destination or scope", async t => {
  const fetch = worker(t);
  const data = { code_challenge: rand(), poll_challenge: rand(), client_id: CLIENT };
  assert.deepEqual(await (await fetch("/health")).json(), { ready: true });
  assert.equal((await fetch("/pair")).status, 404);
  assert.equal((await fetch("http://victronink.example.test/health")).status, 400);
  assert.equal((await post(fetch, "/pair", { ...data, client_id: "other" })).status, 409);
  for (const bad of [
    {}, { ...data, redirect_uri: "https://example.org" }, { ...data, code_verifier: rand() },
    { ...data, scope: "vrm:write" }, { ...data, code_challenge: data.poll_challenge },
    { ...data, code_challenge: rand() + "=" }, { ...data, poll_challenge: "x".repeat(4096) },
  ]) {
    const res = await post(fetch, "/pair", bad);
    assert.equal(res.status, 400);
    assert.deepEqual(await res.json(), { error: "invalid_request" });
  }
  assert.equal((await post(fetch, "/poll", { id: rand(), poll_secret: "bad" })).status, 400);
  assert.equal((await post(fetch, "/poll?id=secret", {})).status, 400);
  assert.equal((await fetch("/pair", { method: "POST", body: JSON.stringify(data) })).status, 400);
});

test("throttle pairing creation separately from pending readers", async t => {
  const fetch = worker(t);
  const { proof } = await pair(fetch);
  let r;
  for (let i = 0; i < 30; i++) {
    r = await post(fetch, "/pair", {});
    if (r.status === 429) break;
  }
  assert.equal(r.status, 429);
  assert.equal(r.headers.get("retry-after"), "60");
  assert.equal((await post(fetch, "/poll", proof)).status, 202);
});

test("late alarm delivery never permits pairing after the ten-minute deadline", async t => {
  const fetch = worker(t, CLIENT, true);
  const { id, callback, headers, proof } = await login(fetch);
  const remaining = await fetch.expire(id, true);
  assert.ok(remaining > 500_000 && remaining <= 600_000);
  assert.equal((await fetch(callback + "&code=late", { headers })).status, 410);
  assert.equal((await post(fetch, "/poll", proof)).status, 410);
});

test("the real alarm removes an unclaimed approval with a maximum lifetime of 60 seconds", async t => {
  const fetch = worker(t, CLIENT, true);
  const { id, callback, headers, proof } = await login(fetch);
  assert.equal((await fetch(callback + "&code=valid", { headers })).status, 303);
  const remaining = await fetch.expire(id, false);
  assert.ok(remaining > 0 && remaining <= 60_000);
  for (let i = 0; i < 25; i++) {
    const res = await post(fetch, "/poll", { ...proof, poll_secret: rand() });
    if (res.status === 410) break;
    assert.equal(res.status, 401);
    await new Promise(resolve => setTimeout(resolve, 100));
  }
  assert.equal((await post(fetch, "/poll", proof)).status, 410);
});

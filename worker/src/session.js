import { DurableObject } from "cloudflare:workers";

export const PAIR_SECONDS = 600;
const CODE_SECONDS = 60;
const encoder = new TextEncoder();

export function equal(a, b) {
  return a.length === b.length &&
    crypto.subtle.timingSafeEqual(encoder.encode(a), encoder.encode(b));
}

// One SQLite-backed object per random pairing ID. Only the Worker can call
// these methods. All comparisons and transitions after a read are synchronous
// until a storage operation engages the Durable Object's input/output gates.
export class Pairing extends DurableObject {
  async create(origin, client, challenge, proof) {
    const match = String(crypto.getRandomValues(new Uint32Array(1))[0] % 1_000_000).padStart(6, "0");
    const expires = Date.now() + PAIR_SECONDS * 1000;
    const store = this.ctx.storage;
    if (store.kv.get("session")) throw new Error("Pairing already exists");
    store.kv.put("session", { origin, client, challenge, proof, match, expires });
    await store.setAlarm(expires);
    return match;
  }

  #active(origin) {
    const s = this.ctx.storage.kv.get("session");
    // Alarms can be delivered late. Never use an expired record.
    return s && s.expires > Date.now() && s.origin === origin && s.client === this.env.CLIENT_ID
      ? s : null;
  }

  preview(origin) {
    const s = this.#active(origin);
    return s?.challenge ? s.match : null;
  }

  // A link preview cannot start login. Only the phone's explicit confirmation
  // commits the browser binding and consumes the start link.
  start(origin, browser, state) {
    const s = this.#active(origin);
    if (!s?.challenge) return null;
    const { challenge, match, ...pending } = s;
    this.ctx.storage.kv.put("session", { ...pending, browser, state });
    return challenge;
  }

  async finish(origin, browser, state, code) {
    const s = this.#active(origin);
    if (!s?.state || !equal(s.state, state) || !equal(s.browser, browser)) return false;
    const expires = Math.min(s.expires, Date.now() + CODE_SECONDS * 1000);
    // Null represents an explicit OAuth error. Never store provider error text.
    this.ctx.storage.kv.put("session", { origin, client: s.client, proof: s.proof, expires, code });
    await this.ctx.storage.setAlarm(expires);
    return true;
  }

  async read(origin, proof, cancel) {
    const s = this.#active(origin);
    if (!s) return { status: 410 };
    if (!equal(s.proof, proof)) return { status: 401 };
    if (!cancel && !Object.hasOwn(s, "code")) return { status: 202 };
    // Consume before releasing the code. A lost successful response requires
    // a fresh QR instead of permitting a replay from another caller.
    await this.ctx.storage.deleteAll();
    if (cancel) return { status: 204 };
    return s.code ? { status: 200, code: s.code } : { status: 403 };
  }

  async alarm() {
    await this.ctx.storage.deleteAll();
  }
}

import { fileURLToPath } from "node:url";
import { readFileSync, readdirSync } from "node:fs";
import { Miniflare } from "miniflare";
import cfg from "../wrangler.json" with { type: "json" };

export function worker(t, client = "reader-test", timeTest = false) {
  const root = fileURLToPath(new URL("../", import.meta.url));
  const modules = {};
  for (const file of readdirSync(root + "src")) {
    const path = "src/" + file;
    modules[path] = { type: "esm", contents: readFileSync(root + path, "utf-8") };
  }
  // Only the local test entrypoint can manipulate deadlines. Production
  // has no testing endpoints, clock settings, or credential inspection API.
  const mainModule = timeTest ? "clock.js" : cfg.main;
  if (timeTest) modules[mainModule] = {
    type: "esm",
    contents: `
      export { default } from "./src/index.js";
      import { Pairing as Session } from "./src/index.js";
      export class Pairing extends Session {
        async expire(late) {
          const store = this.ctx.storage;
          const s = store.kv.get("session");
          if (late) store.kv.put("session", { ...s, expires: Date.now() - 1 });
          else await store.setAlarm(Date.now());
          return s.expires - Date.now();
        }
      }`,
  };
  const env = client ? { CLIENT_ID: { type: "text", value: client } } : {};
  env.PAIRING_ORIGIN = { type: "text", value: "https://victronink.example.test" };
  const exports = {};
  for (const { name, class_name } of cfg.durable_objects.bindings) {
    env[name] = { type: "durable-object", worker: cfg.name, exportName: class_name };
    exports[class_name] = { type: "durable-object", storage: "sqlite" };
  }
  for (const { name, namespace_id, simple } of cfg.ratelimits) {
    env[name] = { type: "rate-limit", namespace: namespace_id, simple };
  }
  const mf = new Miniflare({ cf: false, logRequests: false, workers: [{ config: {
    name: cfg.name, compatibilityDate: cfg.compatibility_date,
    manifest: { modules, modulesRoot: root, mainModule },
    env, exports,
  } }] });
  t.after(() => mf.dispose());
  const fetch = (path, init = {}) => mf.dispatchFetch(new URL(path, "https://victronink.example.test").href, { ...init, redirect: "manual" });
  if (timeTest) fetch.expire = async (id, late) => {
    const ns = await mf.getDurableObjectNamespace("PAIRS");
    return ns.get(ns.idFromName(id)).expire(late);
  };
  return fetch;
}

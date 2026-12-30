# Victronink pairing Worker

One deployment handles sign-in for every reader using that deployment's public OAuth client. Scan the reader's QR code on a phone, check the six digits, then sign in at Victron and approve read-only access. The reader collects the one-use code and talks directly to Victron for tokens, renewals and MCP readings.

## Current deployment

Victron accepted `https://victronink.octoleo.workers.dev/oauth/callback`. The public client ID is in `vars.CLIENT_ID` in [wrangler.json](wrangler.json) and in the [reader settings](../reader/lib/deployment.lua). Git deployments supply it automatically. Skip registration and manual variables for this hostname. Check [Worker health](https://victronink.octoleo.workers.dev/health) for `{"ready":true}`, then test phone sign-in separately.

## Set up another hostname

Before deploying a fork, remove `vars.CLIENT_ID` in `worker/wrangler.json`, reset `reader/lib/deployment.lua` to `return {}` and use your own repository in the steps below. Keep each deployment's registration record separate.

1. In [Workers & Pages](https://dash.cloudflare.com/?to=/:account/workers-and-pages), choose **Create application → GitHub**. Select your fork. If the Worker already exists, use its **Settings → Builds → Connect** instead.
2. Use the settings below. Choose **Deploy**. The configuration creates the SQLite-backed Durable Object and rate limit bindings. The [Workers Free plan](https://developers.cloudflare.com/durable-objects/platform/pricing/) supports these objects within its quotas.
3. Open the deployed Worker's **Settings → Domains & Routes**. Copy its public HTTPS address. Use the stable address for the production branch. Keep it available to both the phone and the reader.
4. Append `/health` to the address in a browser. The expected first response is `{"ready":false}`. This confirms the Worker is reachable before registration. Only the public address is needed to start registration.

| Cloudflare field | Value |
| --- | --- |
| Project name | `victronink` |
| Production branch | Keep the default, `main` |
| Advanced settings → Path | `worker` |
| Build command | Leave empty |
| Deploy command | `npx wrangler deploy` |
| Enable Preview builds | Off |
| Protect with Cloudflare Access | Off for public pairing |
| Node.js version | 24 (set `NODE_VERSION` to `24` only if needed) |

If the setup screen has no branch selector, Cloudflare uses the repository default. For an existing Worker, verify **Settings → Build → Branch control** points to `main`.

### Register with Victron and enable sign-in

Register **once per deployment**, using its exact HTTPS address and the fixed callback path `/oauth/callback`. Skip registration if the operator already has a verified record. The [registration helper](../service/register_public.py) runs locally. It does not need a VRM login or a permanent server.

From the repository root on Linux, enter the Worker address without a path. The first command below prompts for that address. Check the callback shown by the dry run before proceeding.

```bash
read -rp "Public Worker origin: " origin
python3 service/register_public.py --origin "$origin"
```

For a new deployment only, submit one registration request. If the request times out or Victron returns different settings, keep the private record and investigate before attempting another registration.

```bash
python3 service/register_public.py --origin "$origin" --apply
```

Write the verified public settings to the reader and retrieve just the **public client ID** from the local record.

```bash
python3 service/register_public.py --origin "$origin" --configure-reader
python3 service/register_public.py --origin "$origin" --show-id
```

1. Set `vars.CLIENT_ID` in `worker/wrangler.json` to the public ID printed above. Commit the Worker and reader settings together and push to the production branch.
2. Confirm `/health` returns `{"ready":true}`. This indicates a configured ID. Verify login separately with the [reader](../README.md) configured for the same origin and ID. Scan the QR code, match the digits and confirm the expected installation and real dashboard readings.
3. Keep the full registration record private. Never enter a client secret, personal VRM token or password in Cloudflare or Git.

## Operating limits

- A pairing expires after ten minutes. The Worker checks the browser cookie and OAuth state, and accepts a single callback. An approved code remains available for up to 60 seconds and expires no later than the pairing. A successful collection or cancellation deletes the live record. A lost response requires a new QR.
- The Worker stores hashes of the polling secret and browser proof. The separate PKCE verifier stays on the reader. The phone must use the same browser throughout sign-in and allow first-party cookies.
- Keep logging of callback URLs and request bodies disabled. OAuth callbacks contain short-lived codes. Cloudflare applies its own infrastructure and backup retention. The Worker does not fetch installation data or exchange OAuth codes.
- Cloudflare's [rate limit bindings](https://developers.cloudflare.com/workers/runtime-apis/bindings/rate-limit/) approximate per-IP limits per location. If the account already uses namespace IDs `86247101` or `86247102`, assign unused numbers in `wrangler.json`.
- Only deploy trusted code to the callback origin. Changing the hostname requires a matching Victron registration and reader configuration. See [Cloudflare Git integration](https://developers.cloudflare.com/workers/ci-cd/builds/) and [workers.dev routing](https://developers.cloudflare.com/workers/configuration/routing/workers-dev/).

## Local verification

Use Node.js 24 from this directory. The tests exercise Cloudflare's local runtime, SQLite storage, concurrent polls, rejection, cancellation, expiry and alarms. The authorization response is simulated. No account or live OAuth grant is needed.

```bash
npm ci
npm test
npx wrangler deploy --dry-run
```

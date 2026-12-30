# Victronink

A read-only [Victron VRM](https://vrm.victronenergy.com/) energy dashboard for Xteink X4 Classic and X4 Pro. The dashboard shows solar, battery, grid, consumption and daily energy. Tap a card or use the direction keys and OK for details.

[Dashboard illustration](art/dashboard.png) · [Reader source](reader) · [Cloudflare setup](worker) · [Validation](VALIDATION.md)

## Sign in with a phone

1. Open Victronink on a Wi-Fi connected reader. Choose **Show QR code**. On a shared reader, first turn off **Settings → Stay signed in**.
2. Scan the QR code with an iPhone or Android camera. Check that the six digits on the phone match the reader and tap **Continue to Victron**. Only approve a code you requested on your own reader.
3. Sign in on Victron’s website and approve **read-only** access. Keep the same browser open throughout. Return to the reader.
4. A single installation opens automatically. Choose one if several appear. **Settings → Change installation** reopens the list.

A code lasts ten minutes. If you cancel, lose the connection during collection or receive an expired code, request a new one. **Pairing setup pending** means the build still needs an operator to register the real address and supply the public client ID. The reader shows no synthetic login link.

## What goes where

The Cloudflare Worker temporarily matches the phone with the correct reader. The phone sees only the browser link and matching digits. The reader generates its own PKCE verifier and a separate polling secret. Once Victron redirects the browser to the Worker, the reader can collect the single-use approval code for up to 60 seconds. The Worker deletes the active record on collection. It never makes dashboard requests or exchanges the code.

The reader exchanges the code directly at Victron, requests read-only `vrm:read` access for [Victron MCP](https://mcp.victronenergy.com/mcp), and renews access with Victron. A paired reader can refresh when the Worker is unavailable. Signing in again requires the Worker. This flow needs no phone app, personal token entry or hosted Python service.

- Saved credentials and readings use AES-GCM bound to this reader’s app identifier and the deployment. The identifier is not a hardware secret. Protect the device and storage card. Turning off **Stay signed in** keeps the login and readings in memory for this session and disables saved sleep updates.
- **Disconnect reader** clears the local login and readings and asks Victron to revoke the refresh token. If the request fails, check access in VRM. A lost device also requires remote revocation.
- Studio preview networking passes through Studio’s proxy. Use a trusted preview session. Keep login links, registration responses, access tokens, backups and logs private.
- The QR reader ignores older personal tokens. The [token build](legacy) remains available separately. Remove any old token from Studio and revoke it in VRM when switching. The [original Python pilot](service) is independent.

## Pairing service

This build uses [victronink.octoleo.org](https://victronink.octoleo.org/health). Victron accepted the exact callback `https://victronink.octoleo.org/oauth/callback` for a public client with read-only access. The reader and Worker share its public client ID through `reader/lib/deployment.lua` and `worker/wrangler.json`. No Cloudflare setup or personal API token is needed to use this build.

The installed reader and Xteink Studio use the same sign-in address. When upgrading from the original `workers.dev` build, scan a new QR once. Saved credentials are bound to the old address and public client.

Cloudflare deploys the Worker from the `worker` directory on `main`. The [Worker guide](worker/README.md) explains how to check this deployment or register a different hostname.

## Dashboard

The ring on the right of the system status row fills clockwise as the seconds count down to the next live reading. To reduce E Ink redraws, it updates at 45, 30, 15 and 5 seconds remaining. Three dots appear if a request takes longer than 2.5 seconds. A longer retry delay appears in minutes. **Details** shows the latest report time.

Current readings come from `get_live_status` about once a minute. The same request includes **System overview** for DC and AC solar power and consumption on the AC input and output. Detail pages omit missing values and keep measured zeros. Set the installed solar capacity in **Settings** to show the rating and scale. Grid export is negative. The battery at top right belongs to the reader.

Daily totals come from `get_energy_stats` for the installation’s local day, normally every 15 minutes. The app calls `list_installations` on login and site change. It makes no equipment changes.

The sleep screen shows the clock at the last wake and the report time in the reader’s local time. It uses the space below the cards for larger daily totals. The X4 draws one frame per wake, so the countdown only runs while the dashboard is open.

**Settings** also controls display name, scales, keep-awake mode and the sleep screen. The device may suspend Wi-Fi wake-ups while reading or on low battery. Saved readings keep their report time. The reader backs off on failures and respects server retry delays. The [header artwork](art/energy.svg) is shared with the launcher icons.

## Studio and tests

Use compatible Gancao firmware with XTApp API 2.42. Follow the [international XTApp Studio MCP instructions](https://github.com/linchuanXu/xtapp-studio-mcp-intl) and set `XTAPP_STUDIO_CONTROL_URL=https://inkapp.xteink.com` for [InkApp Studio](https://inkapp.xteink.com/studio). Pass the absolute path to **reader** as `projectDir` to `run_xtapp_preview`. Choose `x4_pro` or `x4_classic`. Open the exact session URL, sign in and rerun the project. Use the [offline walkthrough](review) for a visual demonstration with illustrative readings.

Run the reader tests on Linux with Python 3.12.

```bash
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r tests/requirements.txt
python test.py --reader
```

For the full suite use Node.js 24 as well. This runs the Worker in Cloudflare’s local runtime, tests the actual reader handoff with simulated Victron replies and checks the original pilot with SQLite and temporary PostgreSQL. Run as a regular user.

```bash
python -m pip install -r service/requirements.txt pgserver==0.1.4
(cd worker && npm ci && npx wrangler deploy --dry-run)
ENERGY_TEST_POSTGRES=1 python test.py
```

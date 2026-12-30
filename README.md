# Victronink

A read-only [Victron VRM](https://vrm.victronenergy.com/) energy dashboard for Xteink X4 Classic and X4 Pro. The dashboard shows solar, battery, grid, consumption and daily energy. Tap a card or use the direction keys and OK for details.

[Dashboard illustration](art/dashboard.png) · [Reader source](reader) · [Cloudflare setup](worker) · [Validation](VALIDATION.md)

## Sign in with a phone

1. Open Victronink on a Wi-Fi connected reader. Choose **Show QR code**. On a shared reader, first turn off **Settings → Stay signed in**.
2. Scan the QR code with an iPhone or Android camera. Check that the six digits on the phone match the reader and tap **Continue to Victron**. Only approve a code you requested on your own reader.
3. Sign in on Victron’s website and approve **read-only** access. Keep the same browser open throughout. Return to the reader.
4. A single installation opens automatically. If you have several, select one before the first reading. With **Stay signed in** enabled, the reader remembers that installation by its VRM ID across restarts and sleep. **Settings → Change installation** opens the list at your current selection. Cancelling leaves it unchanged.

A code lasts ten minutes. If you cancel, lose the connection during collection or receive an expired code, request a new one. **Pairing setup pending** means the build still needs an operator to register the real address and supply the public client ID. The reader shows no synthetic login link.

## What goes where

The Cloudflare Worker temporarily matches the phone with the correct reader. The phone sees only the browser link and matching digits. The reader generates its own PKCE verifier and a separate polling secret. Once Victron redirects the browser to the Worker, the reader can collect the single-use approval code for up to 60 seconds. The Worker deletes the active record on collection. It never makes dashboard requests or exchanges the code.

The reader exchanges the code directly at Victron, requests read-only `vrm:read` access for [Victron MCP](https://mcp.victronenergy.com/mcp), and renews access with Victron. A paired reader can refresh when the Worker is unavailable. Signing in again requires the Worker. This flow needs no phone app, personal token entry or hosted Python service.

- Saved credentials and readings use AES-GCM bound to this reader’s app identifier and the deployment. The identifier is not a hardware secret. Protect the device and storage card. Turning off **Stay signed in** keeps the login and readings in memory for this session and disables saved sleep updates.
- **Settings → Refresh VRM** starts a new MCP session and fetches live readings and Today for the selected installation. It keeps you signed in.
- **Settings → Sign out** asks for confirmation, clears the local login and saved readings, and requests revocation from Victron. If the request fails, check access in VRM. To switch accounts, choose **Show QR code** and sign in with the new account on your phone.
- Studio preview networking passes through Studio’s proxy. Use a trusted preview session. Keep login links, registration responses, access tokens, backups and logs private.
- QR sign-in is the only supported login. If you previously entered a personal token in an older build, revoke it in VRM and remove the saved value from Studio. Updating the reader cannot revoke a separate personal token.

## Pairing service

This build uses [victronink.octoleo.org](https://victronink.octoleo.org/health). Victron accepted the exact callback `https://victronink.octoleo.org/oauth/callback` for a public client with read-only access. The reader and Worker share its public client ID through `reader/lib/deployment.lua` and `worker/wrangler.json`. No Cloudflare setup or personal API token is needed to use this build.

The installed reader and Xteink Studio use the same sign-in address. When upgrading from the original `workers.dev` build, scan a new QR once. Saved credentials are bound to the old address and public client.

Cloudflare deploys the Worker from the `worker` directory on `main`. The [Worker guide](worker/README.md) explains how to check this deployment or register a different hostname.

## Dashboard

The numeric countdown shows when the reader will next try to update. It runs during requests and outages. To limit E Ink redraws it ticks every five seconds, then every second for the last five seconds. Wi-Fi status sits above the reader clock. The battery gauge shows the installation battery.

Every minute the reader requests live readings with `get_live_status` and the installation’s local-day totals with `get_energy_stats`. Both use the selected VRM installation ID. The **System overview** readings include DC and AC solar power and consumption on the AC input and output when available. The Consumption card lists **Essential** (output-side loads) above **Non-Essential** (input-side loads). These are the loads measured on each side of the inverter. The large number is total AC consumption reported by Victron. Detail pages omit missing values and keep measured zeros. Set the installed solar capacity in **Settings** to show the rating and scale. Grid export is negative.

When Wi-Fi drops, Victronink keeps the last readings and shows their age. It retries every minute and resumes automatically when it can reach Victron. A server retry deadline can extend the countdown. The app only lists installations on sign-in and when you choose **Change installation**. It makes no equipment changes.

The sleep screen shows the clock at the last wake and the report time in the reader’s local time. It uses the space below the cards for larger daily totals. The X4 draws one frame per wake, so the countdown only runs while the dashboard is open.

**Settings** also controls display name, scales, keep-awake mode and the sleep screen. The device may suspend Wi-Fi wake-ups while reading or on low battery. Saved readings keep their report time. The [header artwork](art/energy.svg) is shared with the launcher icons.

## Studio and tests

Use compatible Gancao firmware with XTApp API 2.42. Follow the [international XTApp Studio MCP instructions](https://github.com/linchuanXu/xtapp-studio-mcp-intl) and set `XTAPP_STUDIO_CONTROL_URL=https://inkapp.xteink.com` for [InkApp Studio](https://inkapp.xteink.com/studio). Pass the absolute path to **reader** as `projectDir` to `run_xtapp_preview`. Choose `x4_pro` or `x4_classic`. Open the exact session URL, sign in and rerun the project. Use the [offline walkthrough](review) for a visual demonstration with illustrative readings.

Run the reader tests on Linux with Python 3.12.

```bash
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r tests/requirements.txt
python test.py --reader
```

For the full suite, also install Node.js 24. The suite runs the Worker locally, checks the public registration helper offline and exercises QR pairing through the reader and Worker with simulated Victron replies.

```bash
(cd worker && npm ci && npx wrangler deploy --dry-run)
python test.py
```

See the [walkthrough checks](review/README.md) for optional offline rendering and navigation tests.

<p align="center">
  <a href="docs/store/cover.png"><img src="docs/store/cover.png" width="100%" alt="Victronink — Victron VRM dashboard for Xteink readers. “Energy. Anytime. Anywhere.” — Victron Energy"></a>
</p>

<p align="center">
  <a href="#getting-started">Get started</a> ·
  <a href="#devices-and-languages">Devices and languages</a> ·
  <a href="PRIVACY.md">Privacy policy</a> ·
  <a href="#artwork">Artwork</a> ·
  <a href="#build-and-test">Build and test</a>
</p>

# Victronink

Victronink is a read-only [Victron VRM](https://vrm.victronenergy.com/) dashboard for Xteink readers. Scan a QR code with your phone to see solar production, battery charge, grid imports and exports, and daily energy use on one screen.

[Dashboard](#dashboard) · [Solar](#solar) · [Battery](#battery) · [Grid](#grid) · [Consumption](#consumption) · [Today](#today) · [Sleep screen](#sleep-screen)

The dashboard adapts to the measurements your installation reports. The examples below use sample readings drawn by the reader app.

## Devices and languages

Victronink supports **X4 Pro** and **X4 Classic** running Gancao (Licorice) firmware with XTApp API 2.42. Tap a card on the Pro. On the Classic, use the direction keys to move between cards, **OK** to open one and **Back** to return.

Victronink 1.0.0 follows the reader’s system language. It includes **11 languages** — English, 简体中文, 繁體中文, Deutsch, Español, Français, Italiano, 日本語, Nederlands, Русский and Svenska. The languages available in the reader’s menu depend on its firmware. Other languages fall back to English.

The pairing page uses your phone browser’s preferred language from the same list. Victron controls its own sign-in page. Installation names stay as entered in VRM.

## Getting started

1. Connect the reader to Wi-Fi and open **Victronink**. On a shared reader, turn off **Settings → Stay signed in** before pairing.
2. Choose **Show QR code** and scan it with an iPhone or Android camera. Check that the six digits match on both screens. Only approve a code you requested on your own reader.
3. Tap **Continue to Victron**. Sign in on Victron’s website and approve read-only access in the same browser. Return to the reader.
4. If you have one installation, it opens automatically. If you have several, choose one by name and VRM ID. With **Stay signed in** enabled, the reader remembers your choice across restarts and sleep.

Use **Settings → Change installation** to switch sites. Cancelling keeps your current selection. You can also set a short display name and adjust the power scales for the selected site.

<p align="center">
  <a href="docs/screens/sign-in.png"><img src="docs/screens/sign-in.png" width="32%" alt="Sign-in screen with Show QR code selected"></a>
  <a href="docs/screens/settings.png"><img src="docs/screens/settings.png" width="32%" alt="Settings for the sleep screen, scales, installation, sign-out and VRM refresh"></a>
</p>

The QR code expires after ten minutes. If it expires or the connection drops during approval, request a new code. You can sign in from a phone browser without installing a companion app or typing a personal token on the reader.

## Dashboard

The cards show power in watts or kilowatts. Open a card to inspect its readings, or choose **Details** for a summary and the report times. The detail buttons follow the cards currently on screen.

<p align="center">
  <a href="art/dashboard.png"><img src="art/dashboard.png" width="30%" alt="Solar producing 8.40 kW while the battery charges and the grid receives 4.80 kW"></a>
  <a href="docs/screens/importing.png"><img src="docs/screens/importing.png" width="30%" alt="With solar at zero, the grid supplies 1.48 kW and the battery supplies 920 W"></a>
  <a href="docs/screens/consumption.png"><img src="docs/screens/consumption.png" width="30%" alt="Consumption details showing 1.64 kW of essential loads and 760 W of non-essential loads"></a>
</p>

In the first example, the panels produce **8.40 kW**. The home uses **2.40 kW**, the battery takes **1.20 kW** and **4.80 kW** goes to the grid. In the second, the same home runs on the grid and battery together.

## Solar

Check total PV power and the separate DC and AC contributions when VRM reports them. Enter the installed rating in **Settings → Solar capacity** to add a scale to the production bar.

## Battery

The gauge shows the installation battery’s state of charge. Positive power means charging and negative power means discharging. The card also shows the state, voltage and current when available.

## Grid

The arrow shows whether you’re importing or exporting. Open **Grid** to see signed power and today’s energy in each direction. Imports are positive and exports are negative. **Settings → Grid scale** sets the range of the bar.

## Consumption

The large number shows total AC consumption. **Essential** covers loads on the inverter’s AC output. **Non-Essential** covers loads on the AC input side. A home can import from the grid while **Non-Essential** reads **0.00 kW** if all its loads are on the output side.

## Today

Daily energy totals use **kWh** and follow the installation’s local day. After the first live reading, the reader requests solar production, consumption, imports and exports. The time beside **Today** tells you when the totals were last updated.

A measured zero stays visible. Missing readings disappear, the remaining cards fill the space and the totals fit into fewer rows. The examples show a site with fewer measurements, a dashboard without a grid reading and the sleep screen.

<p align="center">
  <a href="docs/screens/partial.png"><img src="docs/screens/partial.png" width="30%" alt="Only DC solar and Essential are available, with two daily totals in one row"></a>
  <a href="docs/screens/three-cards.png"><img src="docs/screens/three-cards.png" width="30%" alt="Consumption spans the full width when Grid is absent, with a measured zero for Non-Essential"></a>
  <a href="docs/screens/sleep.png"><img src="docs/screens/sleep.png" width="30%" alt="Sleep screen with the last report time and larger daily energy totals"></a>
</p>

## Sleep screen

Leave **Stay signed in** enabled and choose **Settings → Use as sleep screen**. The last wake time and the report time appear in the reader’s local time. Larger daily totals take the place of the buttons.

The reader draws one frame per wake. Victronink requests a Wi-Fi update every minute while locked. These wakes use extra battery and the firmware may suspend them while reading or on low battery. Books can use their own static sleep cover.

## Staying connected

The countdown shows when the open dashboard will next try to refresh. It advances in five-second steps to reduce E Ink redraws, then every second for the final five seconds. **Settings → Keep dashboard awake** keeps the dashboard open.

Every minute the reader asks [Victron MCP](https://mcp.victronenergy.com/mcp) for live power with `get_live_status` and daily energy with `get_energy_stats`. Both use the selected VRM installation ID. **Settings → Refresh VRM** opens a fresh MCP session and requests both sets of readings immediately while keeping you signed in.

## Fast reopening and offline access

With **Stay signed in** enabled, Victronink can reopen your saved readings while it reconnects. If Wi-Fi is asleep, opening the dashboard starts a VRM request immediately so the reader can join a saved network. Victronink asks the reader to keep Wi-Fi on while the app is open. This uses extra battery. Locking or exiting ends that request to keep Wi-Fi on.

If the network drops, the countdown continues. The app retries every minute and checks for reconnection every five seconds. When Wi-Fi returns, the app refreshes live readings and daily totals. Victron’s retry limits still apply.

On the dashboard and sleep screen, the status row shows the last reported Victron state, such as **ESS · Charging**. The Wi-Fi icon shows the reader’s connection. Open **Settings** to check for a request error or choose **Refresh VRM** to try again.

**Today** shows the time of its last successful update in the reader’s local time. For example, **Totals · 10:28** means the reader last received valid daily figures at 10:28. If only live power updates, the daily figures and their time stay unchanged. If only the totals update, the last live readings and system state remain on screen. Totals expire at the installation’s local midnight.

## Privacy and sign-out

Read the [privacy policy](PRIVACY.md) for what the phone, pairing service and reader handle, how long data stays available and how to remove access.

- The [pairing service](https://victronink.octoleo.org/health) matches your phone to your reader. The reader creates a private polling secret and a PKCE verifier. After approval, the reader has up to 60 seconds to collect the single-use code. The Worker deletes the active record on collection.
- The reader exchanges that code directly with Victron, renews its own access and requests readings with the `vrm:read` scope. The Worker handles sign-in only. A paired reader can keep refreshing during a Worker outage. Victronink cannot change equipment settings.
- Saved credentials and readings use AES-GCM bound to the reader’s app identifier and deployment. The identifier is not a hardware secret. Protect the reader and storage card. Turning off **Stay signed in** keeps the session in memory and disables saved sleep updates.
- **Settings → Sign out** asks for confirmation, clears the local login and saved readings, and requests revocation from Victron. If revocation fails, check access in VRM. To switch accounts, scan a new QR code and sign in with the other account on your phone.

## Compatibility and limits

- Readings depend on the selected installation’s VRM system overview and your account permissions. A missing measurement can mean the equipment is offline or VRM has stopped reporting it.
- When upgrading from the original `workers.dev` build, sign in again with a fresh QR code. If you used a personal token in an older version, revoke it in VRM and remove the saved value from Studio. Updating the app cannot revoke a separate token.
- Studio routes preview requests through its proxy. Only use trusted sessions. Keep session URLs, pairing links, registration responses, credentials, logs and backups private.

## Artwork

<p align="center">
  <a href="docs/store/icon.png"><img src="docs/store/icon.png" width="256" alt="White sine-wave cable with an orange plug above the Victronink name on blue"></a>
</p>
<p align="center">
  <a href="docs/store/icon.svg">Vector icon</a> ·
  <a href="docs/store/icon.png">512 × 512 icon</a> ·
  <a href="docs/store/cover.png">1200 × 675 banner</a> ·
  <a href="docs/store/cover.svg">Editable banner</a> ·
  <a href="reader/assets/app_icon_s.png">Reader icon</a> ·
  <a href="reader/assets/brand_header.png">Sign-in logo</a>
</p>

“Energy. Anytime. Anywhere.” is [Victron Energy’s slogan](https://www.victronenergy.com/this-is-victron). Victronink is an independent project with its own [cable logo](art/energy.svg).

With Node.js 24, Inkscape 1.4 and Noto Sans installed, run `node art/brand.mjs` for the banner and icon. Run `sh art/export.sh` for the monochrome reader assets. The [walkthrough guide](review/README.md) covers the screen illustrations.

## Build and test

Open [reader](reader) in [InkApp Studio](https://inkapp.xteink.com/studio). It contains the [manifest](reader/manifest.json), Lua code, languages and reader assets. The examples and colour artwork stay outside the installed app.

For [Studio MCP](https://github.com/linchuanXu/xtapp-studio-mcp-intl), set `XTAPP_STUDIO_CONTROL_URL=https://inkapp.xteink.com`. Pass the absolute path to `reader` as `projectDir` to `run_xtapp_preview`. Choose `x4_pro` or `x4_classic`, open the returned session URL, sign in to Studio and rerun the preview.

### Pairing service

The included build uses `https://victronink.octoleo.org/oauth/callback`. The [reader configuration](reader/lib/deployment.lua) and [Worker configuration](worker/wrangler.json) share the registered public client ID. Users can sign in without setting up Cloudflare.

Cloudflare deploys [worker](worker) from `main`. If you host a fork or see **Pairing setup pending**, follow the [Worker guide](worker/README.md) to check the deployment and register your callback.

### Tests

Run the reader tests from the repository root on Linux with Python 3.12.

```sh
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r tests/requirements.txt
python test.py --reader
```

For the full suite, also install Node.js 24. The tests run the Worker locally, exercise registration offline and pair the Lua reader through the Worker with simulated Victron replies.

```sh
(cd worker && npm ci && npx wrangler deploy --dry-run)
python test.py
```

See the [validation notes](VALIDATION.md) for test coverage and hardware checks. The [offline walkthrough](review/README.md) lets you navigate the example screens without a VRM account.

## License

This repository does not currently specify a license for Victronink’s source or original artwork.

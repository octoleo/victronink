# Victronink

A read-only [Victron VRM](https://vrm.victronenergy.com/) dashboard for Xteink X4 Classic and X4 Pro. The 480 × 800 e-ink screen shows solar production, battery charge, grid flow, consumption and today's energy totals. Each card opens a detail view.

**The default app in [reader](reader) talks directly to Victron over HTTPS.** Version 0.2.0 needs a VRM personal access token and Wi-Fi. There is no companion service to host. The source includes no credentials or sample installation.

[Dashboard preview with sample readings](art/dashboard.png) · [Launcher icon](reader/assets/app_icon_s.png)

The header and both launcher sizes use [one vector drawing](art/energy.svg). Run `./art/export.sh` with Inkscape 1.4 to rebuild the three monochrome PNGs. The system adds the rounded launcher frame. The project retains its original `victronink` app ID.

## First connection

1. On a trusted device, create a dedicated [VRM personal access token](https://vrm.victronenergy.com/access-tokens). Limit its permissions to the access you need.
2. Studio's **VRM access token** field is optional. Leave it empty to use an existing reader login or the reader keyboard. When the field accepts input, you can supply the personal token alone and choose **Save and run**. Never enter your VRM password.
3. A single installation opens automatically. For multiple installations, select by name and VRM ID. Use **Settings → Change installation** to switch later.
4. If Studio clears the field as you type, its configuration dialog has not saved the value. Close the dialog and run the preview from the plugin. The reader only remembers a manually entered token after successful verification and site selection. A value configured for a preview is separate from one supplied during installation.

### Where the token goes

- **Studio preview** remembers the value in this browser for the project. Requests pass through Studio's network proxy, including the authentication header. Use a trusted browser and a dedicated token you can revoke.
- **Configured copies** contain the token in plain text in the generated Lua. Keep filled-in packages and test builds private. The [configuration declaration](reader/docs/studio.configuration.json) contains only a field definition and a marker. Studio leaves the source template unchanged. The app saves only a token fingerprint and account and site IDs for reconnection.
- **Unconfigured builds** retain **Enter VRM token** on the reader. This fallback saves the typed token in private XTApp storage, which has no encryption guarantee. Protect the reader and its storage card.
- **Settings → Disconnect reader** clears readings and stops automatic sign-in. It removes any manually stored token. A configured copy and Studio's browser settings still contain the configured token. Revoke the token in VRM to end access, especially if the reader is lost or shared.

Keep tokens out of chat, Git, screenshots and shared files. The app never puts a token into URLs, diagnostic text, display preferences or cached readings.

If upgrading from the hosted 0.1.0 pilot, disconnect it first to release the older server grant. The direct reader ignores the old credentials. The [optional hosted pilot](service/README.md) has a separate build and app ID.

## Operation

- **Pro** supports taps on cards and buttons. **Classic** uses the directional keys, OK and Back. In the installation list, use Previous and Next to move between pages.
- **Details** cycles through the summary and the four cards. Grid export is negative and the arrow points left. Import is positive. The battery in the top right belongs to the reader.
- **Settings** controls display name, solar capacity, grid and load scales, sleep screen and keep-awake mode. The first connection uses VRM's reported PV maximum when available. Set solar capacity to zero to hide the percentage bar. Changing installation resets the view to its own defaults.
- **Use as sleep screen** requires device confirmation. When allowed by firmware the reader wakes, refreshes and returns to sleep. Frequent Wi-Fi use consumes more battery. Low battery, failed connections or reading a book can suspend live updates.

## Data and timing

The reader uses GET requests to the [VRM v2 API](https://vrm-api-docs.victronenergy.com/). The base URL is fixed to `https://vrmapi.victronenergy.com/v2`. The personal token is sent in the `x-authorization` header. The app makes no equipment changes.

| Request | When | Purpose |
| --- | --- | --- |
| `/users/me` | Setup | Validate the token and get the user ID |
| `/users/{user}/installations` | Setup and switching | List available installations |
| `/users/{user}/installations?extended=1&idSite={site}` | Normally every minute | Current readings, active alarm state and latest report time |
| `/installations/{site}/stats?type=live_feed&interval=days&start=…&end=…` | First load and normally every 15 minutes | Energy totals from installation midnight through the current time |

The reader displays the latest VRM report age. The clock at the top uses reader time. Detailed report and totals timestamps use UTC. When Wi-Fi fails the last saved readings keep their original time. The app respects numeric Retry-After delays and backs off on repeated failures. Optional statistics permissions are independent of live access.

Missing readings show dashes. The app prefers VRM totals over individual phases and uses battery voltage times current when VRM omits battery power. Some installations provide only aggregate power. The AC/DC breakdown, grid electrical details and other unavailable values remain blank or show the configured scale. See [validation notes](VALIDATION.md) for device and timing limits.

## Studio and tests

Use compatible Gancao firmware with XTApp API 2.42. Follow the [international XTApp Studio MCP instructions](https://github.com/linchuanXu/xtapp-studio-mcp-intl) and set `XTAPP_STUDIO_CONTROL_URL=https://inkapp.xteink.com` for [InkApp Studio](https://inkapp.xteink.com/studio). Pass the absolute path to **reader** as `projectDir` to `run_xtapp_preview`. Choose `x4_pro` or `x4_classic`. Open the exact session URL, sign in and rerun the project. Use the [offline walkthrough](review) for a visual demonstration with illustrative readings.

Run the direct reader tests on Linux with Python 3.12. Python is only used for development and the optional legacy service.

```bash
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r tests/requirements.txt
python test.py --reader
```

To also run all hosted pilot tests with SQLite and a temporary PostgreSQL cluster, run these commands as a regular user in the same environment.

```bash
python -m pip install -r service/requirements.txt pgserver==0.1.4
ENERGY_TEST_POSTGRES=1 python test.py
```

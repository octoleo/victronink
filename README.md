# victronink

A read-only Victron VRM dashboard for the Xteink X4 Classic and X4 Pro. The 480 × 800 e-ink screen shows solar generation, battery charge, grid flow, household consumption and daily energy totals. Each card opens a detail view.

**Development build 0.1.0** starts unpaired. The reader contains no sample installation, account credentials or preset service address. Live sign-in needs an operator-hosted HTTPS service with a Victron OAuth registration. An InkApp Studio session lets you run the reader UI. The service runs separately.

## First connection

1. Deploy the [Python service](service/README.md) behind HTTPS with [PostgreSQL](service/POSTGRES.md). Register the callback at the same public origin with path `/oauth/callback`. Use the registration utility once per deployment.
2. Run `python prepare_reader.py "$ENERGY_ORIGIN" pilot-reader` from the repository root to create a reader pinned to the deployed service. Only its public address goes into the app. The unconfigured development project also accepts this address under **Settings → Service address**.
3. Open **Connect VRM**, scan the QR code and compare the six digits. On the phone, sign in to Victron and grant read access. Choose the installation and confirm it.
4. The reader opens **HOME ENERGY** when a snapshot arrives. It continues over Wi-Fi without the phone. Under **Settings**, choose **Manage on phone** to switch installations or **Disconnect reader** to remove access.

Never enter a Victron password, API key or token on the reader. The reader stores its own credential and last snapshot. The service keeps upstream grants encrypted.

## InkApp Studio

Use compatible Gancao firmware and the XTApp 2.42 API. Pass only the absolute path of [reader](reader) or the generated `pilot-reader` directory to Studio. The public project includes the foreground and lock entries, Lua modules, English and Chinese translations and the app icon.

Install the [international XTApp Studio MCP](https://github.com/linchuanXu/xtapp-studio-mcp-intl) following its AGENTS.md. For [InkApp Studio](https://inkapp.xteink.com/studio), set `XTAPP_STUDIO_CONTROL_URL=https://inkapp.xteink.com` in the MCP process environment. Start a fresh MCP process. Call `run_xtapp_preview` with `projectDir` and device `x4_pro` or `x4_classic`. Sign in at the exact returned URL and keep it open. Run the project again and check `get_xtapp_preview_status`. Use `restart_xtapp_preview` when switching device models so the worker reloads the correct input capabilities.

For an offline walkthrough with illustrative readings, see [review](review). The [validation notes](VALIDATION.md) separate Studio checks, automated tests and field tests.

## Controls

- **Pro** users can tap any of the four cards, Details or Settings. The top left arrow and bottom dashboard button return from details.
- **Classic** users can move between columns with Left and Right and between rows with Up and Down. OK selects. Back returns to the prior view or exits from the dashboard.
- **Details** opens a summary. The lower right control cycles through Solar, Battery, Grid, Consumption and Summary.
- **Settings** includes the sleep screen, keep awake, installation alias and scales. A solar capacity of zero disables the percentage bar. The grid and consumption scales initially use 5 kW. Set them for the installation. Changing installation clears the old alias and custom scales.
- The upper battery indicator belongs to the reader. The battery card is the Victron system battery. Grid export draws toward the left. Grid import draws toward the right.

## Data and power

The foreground and lock-screen scripts use the same display code and data cache. A connected reader requests a snapshot on opening when due and then normally once per minute. The status line refers to the newest value reported by VRM. A slow upload, network loss or provider backoff can delay readings. The last available frame keeps its original time. Missing readings use dashes. The service requests daily kWh separately every 15 minutes during active use, using the installation's date. The Today timestamp uses UTC.

The offline walkthrough includes the reference illustration's alarm indicator, electrical details and AC/DC splits. The pilot's primary status response lacks those fields. Live mode leaves them unavailable or uses a verified aggregate label. There are no controls for changing an inverter, ESS or any other Victron setting.

**Use as sleep screen** asks for the system's confirmation. Each eligible wake can fetch one snapshot, draw one frame and return to sleep. Unlock to interact. Running Wi-Fi every minute shortens battery life. Unplugged readers below 20% and repeated Wi-Fi failures can suspend lock-screen networking. After three consecutive connection failures, unlock and lock again. Locking in the system book reader uses the static cover. **Keep dashboard awake** controls foreground idle behaviour separately.

## Reproduce the tests

Run these commands from the victronink repository root on Linux with Python 3.12 and time zone data.

```bash
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r service/requirements.txt -r tests/requirements.txt
python test.py
```

The tests run the real Lua code under Lua 5.5 with controlled input, storage and network callbacks. The API test joins it to FastAPI in process and drives the phone forms. The separate layout recorder checks 34 frames, including empty and zero readings. To include temporary PostgreSQL, install pgserver as described in the database guide and run `ENERGY_TEST_POSTGRES=1 python test.py` as a regular user.

## Pilot limits

The development app ID is `victronink`. Confirm the final store identity before release. Before release, verify the registered OAuth callback, refresh and revocation with Victron, confirm polling volume, and test both devices for font fit, TLS, QR scanning, lock timing and power use. The pilot uses one grant per reader and a single service process. Shared ownership and lost-reader recovery remain future work. The included Docker recipe requires a separate container build check. Nothing in this repository deploys a service, installs an app on a reader or publishes to the store.

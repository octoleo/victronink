# Victronink validation

## QR reader 0.3.0

The reader tests exercise the actual Lua entry points with synthetic credentials and power data. The cross-component test drives the Lua reader, a phone form and the production Worker in local workerd with SQLite. Victron’s consent page, code, grant, refresh and MCP replies are simulated. Test credentials only exist in test harnesses.

| Check | Coverage |
| --- | --- |
| Phone login | QR origin, matching digits, browser binding, denial, retries, timeouts, cancelled and concurrent polls, replay prevention, expiry and cleanup |
| Registration | Exact callback and public client, read-only scope, grants, refusal of secrets and incomplete metadata, offline reader configuration |
| Reader | Classic and Pro, English and Chinese, installation selection, optional persistence, encrypted files, scoped cache, lock wake, refresh rotation, revocation and storage faults |
| Transport | JSON and finite SSE, fresh sessions on manual refresh, one-minute retries for live and daily data, partial failures, offline recovery, local midnight and server retry deadlines |
| Accounts | Select by VRM ID, page through and reorder installations, restart, sleep, cancel a switch, confirm sign-out and sign into another account |
| Measurements | System overview filter, phase sums in W and kW, duplicate readings, incomplete pages, individual device exclusion, measured zero and optional solar capacity |
| Display | Header clearance, wider device fonts, numeric countdown during pending and failed requests, missing measurements, sleep layout, local report time and saved data warnings |
| Deployment | Wrangler dry run and a test that the shipped reader sends the configured Worker client ID. Victron accepted the public client for `https://victronink.octoleo.org/oauth/callback`. |

Before release, test phone approval on iPhone and Android, verify grant renewal and compare live measurements with VRM on both readers. Check the Cloudflare hostname from a physical reader, including HTTPS, headers, time budget and battery use. Test a revoked grant and a dropped Wi-Fi connection. The host supports one request at a time and retains at most 128 KiB of each response.

## Historical token reader 0.2.0

Checked 30 December 2026. The automated tests exercise the app's Lua 5.5 entry points and modules with controlled clocks, network callbacks, storage, inputs and display operations. All account, installation and power values in the tests are synthetic.

| Check | Result |
| --- | --- |
| Direct reader | 29 tests passed, including eight Studio configuration tests and one branding test. The tests cover both input modes, single and multiple sites, header-only authentication, offline data, clock rollover, sign-out, permission loss, storage failures, truncated replies and rate limits. |
| Studio configuration | The tests apply the declared substitution to temporary copies of the reader. They check automatic sign-in, invalid input, retry, site choice, wake, disconnect, replacement and removal. The configured token stays out of private files. A blank optional field permits the reader to start with an existing manual login. The X4 Pro preview ran and displayed the new header on the connection screen. |
| Data mapping | Lua assertions passed for aggregate versus phase values, charge and export signs, partial data, real zero versus unavailable, alarm precedence, timestamps and daily energy. Includes leap day and known midnight through 23-hour and 25-hour days. |
| Layout | 47 recording-canvas frames passed bounds and command checks. Font measurements are approximate. |
| Packaging | The international Studio MCP 0.1.30 snapshot collected 11 source files, the 304 × 36 header, 88 × 88 and 200 × 150 icons and the separate configuration declaration without warnings. Both manifests passed its bundled JSON schema. English and Chinese keys match. |
| Offline walkthrough | 25 frames, 87 on-screen links and 100 scene links passed. Chromium completed 16 transitions each at desktop and mobile widths. |
| Optional hosted pilot | 52 service tests passed with SQLite and temporary PostgreSQL. Five tests passed with the original Lua pairing flow and FastAPI. Separate Lua retry, cache and revocation assertions passed. |

Run `python test.py --reader` for the direct app or follow [the full test instructions](README.md#studio-and-tests) for both builds. The [walkthrough checks](review/README.md) run separately.

### Historical REST checks and limits

- Reviewed the [VRM API](https://vrm-api-docs.victronenergy.com/) schemas for users, installation summaries and stats. A credential-free GET to `/v2/users/me` returned HTTP 401. That response was processed by the reader harness and left no credential on disk. Authenticated REST calls are simulated. No real personal token was used.
- A real installation may report only a subset of the extended measurements. The reader understands VRM's aggregate power values and supported per-phase codes. It leaves unavailable readings blank. The latest report time describes the installation as a whole.
- Daily totals use the installation's current UTC offset. If the reader already knows today's midnight, it preserves that start through a daylight-saving transition. A first connection after a transition can use an incorrect start on that day. Without a valid clock or offset, totals stay unavailable.
- The XTApp host limits responses to 128 KiB. An oversized account list or installation response produces an error. There is no unbounded retry loop.
- Before release, test a real token and compare power, daily totals and timestamps against VRM on a physical X4 Classic and Pro. Check network permissions, HTTPS, font fit, Wi-Fi interruption, storage, sleep wake-up and battery life. Simulated callbacks and offline screenshots cannot establish firmware behavior.

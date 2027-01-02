# Victronink validation

## QR reader 1.0.0

The reader tests exercise the actual Lua entry points with synthetic credentials and power data. The cross-component test drives the Lua reader, a phone form and the production Worker in local workerd with SQLite. Victron’s consent page, code, grant, refresh and MCP replies are simulated. Test credentials only exist in test harnesses.

| Check | Coverage |
| --- | --- |
| Phone login | QR origin, matching digits, browser binding, reopening the same QR, denial, retries, timeouts, cancelled and concurrent polls, replay prevention, expiry and cleanup |
| Localization | All 11 catalogs, matching keys and parameters, both X4 input modes, sign-in, site selection, dashboard, details, settings, cached sleep, language change without losing access, decimal comma input and English fallback |
| Phone languages | Five pairing pages in each of 11 languages, browser preferences, regional variants, fallback and privacy link |
| Version | OAuth and MCP user agents and MCP initialization must match the version in the reader manifest |
| Registration | Exact callback and public client, read-only scope, grants, refusal of secrets and incomplete metadata, offline reader configuration |
| Reader | Classic and Pro, all 11 languages, installation selection, optional persistence, encrypted files, scoped cache, lock wake, refresh rotation, revocation and storage faults |
| Transport | JSON and finite SSE, fresh sessions on manual refresh, one-minute retries for live and daily data, partial failures, offline recovery, local midnight and server retry deadlines |
| Wi-Fi | Cold radio with a fresh cache, foreground hold, connection changes during a request, recovery without duplicate requests, sleep time budget, separate live and daily diagnostics in Settings, cancellation and server cooldown |
| Accounts | Select by VRM ID, page through and reorder installations, restart, sleep, a failed first refresh after a switch, cancel a switch, confirm sign-out and sign into another account |
| Measurements | System overview filter, phase sums in W and kW, duplicate readings, incomplete pages, individual device exclusion, measured zero and optional solar capacity |
| Display | Header clearance, wider device fonts, numeric countdown during pending and failed requests, Essential and Non-Essential row order, all 512 combinations of card and daily total visibility across the dashboard and sleep screen, battery gauge bounds, touch and button navigation, local report time, stable system status and the last successful totals timestamp on both screens |
| Deployment | Wrangler dry run and a test that the shipped reader sends the configured Worker client ID. Victron accepted the public client for `https://victronink.octoleo.org/oauth/callback`. |

Before release, test phone approval on iPhone and Android, verify grant renewal and compare live measurements with VRM on both readers. Check the Cloudflare hostname from a physical reader, including HTTPS, headers, time budget and battery use. Test a revoked grant and a dropped Wi-Fi connection. The host supports one request at a time and retains at most 128 KiB of each response.

## Reader Wi-Fi check

1. Save a Wi-Fi network and sign in. Close Victronink, let the radio switch off, then reopen within a minute. The saved dashboard should appear immediately and connect without opening another app.
2. While viewing the dashboard, move out of range. Check that the countdown continues and the previous readings remain visible. Check that the system state stays visible on both screens and connection errors appear in **Settings**. Return to coverage and check the Wi-Fi icon. The **Totals** time advances only when a new daily response arrives. Allow for any server retry delay.
3. Leave the dashboard open for a few minutes, then lock and unlock. Verify that the selected installation is unchanged and that the next eligible update succeeds. The sleep screen follows the firmware’s wake and power limits.

## Reproducing the checks

Run the [reader and full test suites](README.md#build-and-test) from the repository root. The [offline walkthrough](review/README.md) uses the same drawing code with illustrative readings. Its layout checks use approximate font metrics. Confirm the final text spacing in Studio and on the reader.

For the Consumption card, compare **Essential** with the system overview’s output-side consumption and **Non-Essential** with its input-side consumption. Verify that a measured zero stays visible and a missing side is omitted. Check both the card and its detail page.

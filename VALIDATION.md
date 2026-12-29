# victronink validation

The following checks ran on 29 December 2026. The test fixtures are synthetic and outside the reader package.

| Area | Result |
| --- | --- |
| InkApp Studio | XTApp Studio MCP 0.1.30 synchronized the 10 source files and small icon without warnings. Verified the connection page and Settings on X4 Classic with Down, OK and Back, and on X4 Pro with touch and Back. The earlier visual review also covered a dashboard card and its detail view. |
| Service | 52 tests passed with SQLite and temporary PostgreSQL. Checks include reader isolation, retry limits, registration, grants, refresh, expiry and revocation. The SDK uses test transports for these checks. |
| Reader and phone | Five tests run the Lua 5.5 scripts against FastAPI in process. A pinned reader requests a QR code, follows the authorization redirect, checks the callback, selects a site and displays readings. The tests mock external Victron responses. Other checks cover unpaired startup, cancellation, persistence, cached sleep, switching sites and disconnecting. |
| Layout | The recording canvas checks coordinates and command limits across 34 dashboard, detail, settings and lock frames. Font measurements are approximate. |
| Recovery | The Lua link tests exercise delayed retries, cancellation, offline data, invalid responses, storage failures and revocation. |
| Data mapping | A separate authorized read-only sample populated seven numeric measurements and four daily energy fields. The repository contains no customer data. |

## Before a live pilot

- Deploy the service, check its health endpoint, complete the OAuth registration and test consent, refresh and revocation with a real account. Confirm rate limits and the supported polling interval with Victron.
- Check the live QR handoff, application network permissions, TLS, local storage and foreground refresh on both physical models.
- Test battery use, Wi-Fi interruption, font fit, sleep timing, restarts and the built-in book cover exception.
- Build the container image, verify the reverse proxy and perform a database restore drill. Confirm the final app identity before store submission.

# Optional hosted victronink pilot

The [default reader](../reader) uses the [Cloudflare Worker](../worker) during sign-in, then connects directly to Victron MCP. It does not need this pilot service. Use the steps below only for the alternate OAuth pairing flow.

To build the paired reader after configuring the service, run `python prepare_reader.py "$ENERGY_ORIGIN" pilot-reader` from the repository root. Open the generated `pilot-reader` directory in Studio. The [pilot source](pilot) is an overlay that uses the shared dashboard renderer and icon. The build pins the public service address. It never requires a VRM token on the reader.

This single-process FastAPI pilot pairs one reader with one Victron installation. The local demo uses the same HTTP routes and phone forms as the pilot. The demo substitutes a sample provider and an in-memory database. Enabling it requires an explicit choice.

## Try pairing on one computer

Use Python 3.12 on Linux with the system time zone database installed. Run these commands from the service directory.

```bash
python3 -m venv .venv
. .venv/bin/activate
python -m pip install -r requirements.txt
python -m unittest discover -v
python demo.py
```

Open the printed link on that computer, compare the code, select **Try demo**, choose an installation and confirm. The terminal acts as a reader. It prints the four sample readings, revokes its credential and exits. The demo uses port 8000 on loopback and expires in ten minutes. It never contacts Victron.

For repeated local API tests, use the following command.

```bash
ENERGY_MODE=demo python -m uvicorn main:create_app --factory --host 127.0.0.1 --port 8000 --workers 1 --no-access-log
```

## Register the hosted web client once

Use the host that runs this service. Choose the final public HTTPS origin first. The browser and the reader must both be able to reach this origin. Set `ENERGY_ORIGIN` to the actual origin and use the same value on the reader. Run the following commands as the dedicated service account, in the Python environment above. The dry run prints the exact callback URI and sends no request.

```bash
: "${ENERGY_ORIGIN:?Set the public HTTPS origin first}"
install -d -m 700 "$HOME/.config/victronink"
export VRM_REGISTRATION_FILE="$HOME/.config/victronink/victron.registration.json"
python register.py --origin "$ENERGY_ORIGIN" --output "$VRM_REGISTRATION_FILE"
```

Verify the printed callback. Run the following command once to request a client ID for this deployment through the official [Victron registration endpoint](https://mcp.victronenergy.com/.well-known/oauth-authorization-server). Registration creates an application identity. Each person still signs in with Victron on the phone and grants read access.

```bash
python register.py --origin "$ENERGY_ORIGIN" --output "$VRM_REGISTRATION_FILE" --apply
```

The SDK requests only `vrm:read`. The CLI creates a private file with mode 0600 and never prints the secret. Supply `VRM_REGISTRATION_FILE` to the service manager. Keep this file outside the source tree, app package, logs and image. Retain a protected backup and record any secret expiry announced by the CLI. Verify a replacement with Victron before changing the hostname, rotating an expiring credential or switching clients. A different client can require reauthorization of existing readers.

The CLI refuses to overwrite an existing file. An interrupted or unsuccessful request can leave an empty file to prevent accidental duplicate registrations. Check whether Victron issued a client before retrying. If Victron requires pre-registration, use the operator-approved client variables below instead. A published registration endpoint does not guarantee that Victron accepts an arbitrary callback.

## Configure a private Victron pilot

The actual OAuth exchange, refresh policy, revocation behaviour, data access and provider quotas must be tested using a registered client on the intended HTTPS host. The adapter uses MCP 2.4.1, including `OAuthApp` and `UserAuth`, with a pre-registered client, pinned Victron issuer, resource, endpoints and read-only scope. The application persists the original SDK token record as encrypted data in SQL. Each reader has its own grant. The SDK handles PKCE, code exchange, token refresh and revocation. A per-reader lock and database compare-and-set prevent two display requests from rotating the same token.

1. Choose an HTTPS origin and register a Victron OAuth web client for that origin plus `/oauth/callback`. Request only `vrm:read`, authorization code with S256 PKCE and token renewal. Configure that same origin in the reader package. No client credentials go in the reader.
2. Create a dedicated service account and private data directory. Store the following variables with your service manager or secret manager. Keep the key alongside protected backups, separate from the database. Client registration is an operator action performed once.
3. Run one worker behind HTTPS. Suppress access logs and tracing for paths, query strings, cookies, headers, forms and responses throughout the proxy chain. Trust forwarded headers only from your local proxy. Keep the public origin fixed. The reader needs direct HTTPS responses without HTTP redirects.

| Variable | Value |
| --- | --- |
| `ENERGY_MODE` | `victron` |
| `ENERGY_ORIGIN` | Public HTTPS origin without any path, query or fragment |
| `ENERGY_KEY` | Persistent Fernet key for grants and temporary claim delivery |
| `ENERGY_DB` | PostgreSQL connection URI for a hosted pilot, or a private SQLite path. The default is `victronink.sqlite3` in the working directory |
| `VRM_REGISTRATION_FILE` | Private registration file created above. Omit the following three variables when using it |
| `VRM_CLIENT_ID` | Alternative for externally registered clients. Set the approved OAuth client ID |
| `VRM_CLIENT_SECRET` | Confidential client's secret, omitted for an approved public client |
| `VRM_AUTH_METHOD` | Defaults to `client_secret_basic` with a secret, otherwise `none`. Set `client_secret_post` only if required by the registration |

Generate the key once into a new private file and import it into your secret manager.

```bash
python - <<'PY'
import os
from cryptography.fernet import Fernet
with os.fdopen(os.open("energy.key", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as output:
    output.write(Fernet.generate_key())
PY
```

After setting the variables, run the pilot from this directory.

```bash
python -m uvicorn main:create_app --factory --host 127.0.0.1 --port 8000 --workers 1 --no-access-log
```

Check `GET /health` for an OK status and the intended demo flag. This confirms application and database readiness only. The first approved pairing is the provider test. The service runs the matching versioned migrations on startup. See [PostgreSQL setup](POSTGRES.md) for the hosted database. For a local SQLite backup, stop the worker and copy the private database. Verify a restore into an isolated environment with its original key before switching hosts. Never run two services against the same grants.

## Container option

The Dockerfile runs the offline test suite during the build. The final image runs as UID and GID 10001, listens on port 8000, and exposes a health check. Build it from the service directory.

```bash
docker build -t victronink:pilot .
docker run --rm --read-only --tmpfs /tmp --publish 127.0.0.1:8000:8000 \
  --env ENERGY_MODE=demo victronink:pilot
```

The demo container above supplies the HTTP API only. Run `python demo.py` separately when the port is free to exercise the entire pairing flow. For the private pilot, export the configured variables securely in the launching shell. Ensure the private registration file is owned by the service UID 10001 inside the container and has mode 0600. Mount it read-only.

```bash
docker run --detach --name victronink --restart unless-stopped \
  --read-only --tmpfs /tmp --publish 127.0.0.1:8000:8000 \
  --env ENERGY_MODE=victron --env ENERGY_ORIGIN --env ENERGY_KEY \
  --mount "type=bind,src=$VRM_REGISTRATION_FILE,dst=/run/victron.json,readonly" \
  --env VRM_REGISTRATION_FILE=/run/victron.json \
  --env ENERGY_DB --volume victronink-data:/data victronink:pilot
```

For a pre-registered client supplied through environment variables, replace the two registration-file options with `--env VRM_CLIENT_ID --env VRM_CLIENT_SECRET --env VRM_AUTH_METHOD`. Set `ENERGY_DB` explicitly to a PostgreSQL URI reachable from the container, or to `/data/victronink.sqlite3` for SQLite. The loopback publication is for an HTTPS reverse proxy on the host. Configure trusted proxy addresses in Uvicorn’s `FORWARDED_ALLOW_IPS` only after verifying the proxy address seen by the container. Otherwise rate limits apply to the proxy address.

## Reader API

Reader POST operations take an empty body. All bearer credentials travel in the Authorization header.

| Method | Route | Authorization and response |
| --- | --- | --- |
| POST | `/v1/pairings` | Unpaired. Returns id, phone_url, code, expires_in, poll_token and interval |
| GET | `/v1/pairings/{id}` | Poll credential. Status is pending, approved, denied or expired |
| POST | `/v1/pairings/{id}/claim` | Poll credential. Repeats the same reader_token until first use or expiry |
| DELETE | `/v1/pairings/{id}` | Poll credential. Cancels a provisional binding |
| GET | `/v1/display` | Reader credential. Activates the reader and returns the selected snapshot |
| POST | `/v1/reader/management-link` | Reader credential. Single-use phone_url, valid for 300 seconds |
| DELETE | `/v1/reader` | Reader credential. Revokes local access and queues remote revocation |

Pairing expires after 600 seconds. Poll the local service every five seconds during setup. A 401 response indicates a missing or rejected local credential. A 403 on the display route indicates a need to reconnect the provider through management. Respect Retry-After on 429 and 503. Retain the prior timestamp and label unavailable or delayed data on temporary failures.

`energy.py` maps the verified upstream fields to schema version 1. Each metric has a value, unit and quality. Unknowns stay null. The time shown is the newest reported value. The service does not infer the age of every sensor. `display.py` coalesces requests for the same binding and site. It requests status at most once every 60 seconds and daily energy about every 15 minutes while active. Daily totals use installation-local day boundaries. Live measurements that have no verified mapping remain unavailable, including the illustration's grid frequency, voltage, current, AC/DC split and alarm badge.

## Pilot limits

- Each pairing owns its own grant. Managing a reader can replace its grant and selected installation or disconnect that reader. Replacing an installation requires a fresh login. Shared owner accounts, lost-reader recovery and shared connection reuse remain future work.
- Browser sessions, outstanding OAuth flows, management links, rate limits and display caches are local to a single process. Restarting the service requires repeating unfinished browser steps. Reader bindings and encrypted credentials survive pilot restarts. The server deletes the short-lived encrypted claim copy on first reader use.
- Local revocation is immediate. The cleanup worker requests revocation of obsolete provider tokens and retries transient failures. A final warning after five failed attempts means upstream revocation was unconfirmed. The provider should verify how revoking one grant affects other authorizations under the same client before multi-reader rollout.
- Before scaling, add shared rate and refresh coordination, account recovery, hardening and monitored backups. Verify the registered callback and supported polling volume with Victron. No external service is deployed by this package.

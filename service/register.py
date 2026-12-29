"""One-time Victron dynamic client registration for the victronink operator."""
import argparse
import asyncio
from datetime import datetime, timezone
import json
import logging
import math
import os
from pathlib import Path
import re
import stat
import sys
import time
from urllib.parse import urlsplit

import httpx2
from mcp.client.oauth import (
    AuthorizationServerMetadata, Discovery, OAuthSteps, PreRegistrationRequiredError,
    ServerSettings, StepContext,
)

from provider import ISSUER, RESOURCE, SCOPE


def public_origin(origin):
    """Keep the operator's origin compatible with the reader and OAuth callback."""
    origin = origin.removesuffix("/")
    u = urlsplit(origin)
    if (not re.fullmatch(r"https://[a-z0-9.-]+(?::[1-9][0-9]{0,4})?", origin)
            or not u.hostname or "." not in u.hostname or u.hostname.endswith(".localhost")
            or any(not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", part)
                   for part in u.hostname.split(".")) or u.hostname.rsplit(".", 1)[1].isdigit()
            or (u.port or 443) > 65535 or len(origin) > 160):
        raise ValueError("Expected a public HTTPS origin.")
    return origin


def verify(data, origin):
    if not isinstance(data, dict) or (
        data.get("issuer") != ISSUER or data.get("resource") != RESOURCE
        or data.get("scope") != SCOPE or data.get("callback") != public_origin(origin) + "/oauth/callback"
    ):
        raise ValueError("Registration does not match the configured service.")
    client_id, secret, method = data.get("client_id"), data.get("client_secret"), data.get("method")
    if not isinstance(client_id, str) or not client_id.strip() or method not in (
            "none", "client_secret_post", "client_secret_basic"):
        raise ValueError("Invalid client registration.")
    if (method == "none" and secret is not None) or (
            method != "none" and (not isinstance(secret, str) or not secret.strip())):
        raise ValueError("Authentication method does not match the credential.")
    expiry = data.get("expires_at")
    if expiry is not None and (
        type(expiry) not in (int, float) or not math.isfinite(expiry) or expiry <= time.time() + 60
    ):
        raise ValueError("Client registration expired or invalid.")
    return client_id, secret, method


def load_registration(filename, origin):
    fd = os.open(filename, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as source:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077
                or info.st_uid != os.geteuid() or info.st_size > 65536):
            raise ValueError("Use a private regular file owned by the service account.")
        return verify(json.load(source), origin)


async def register(origin, filename, *, http_factory=None):
    callback = public_origin(origin) + "/oauth/callback"
    # The SDK omits request fields such as redirect_uris in RegisteredClient.extra.
    # Validate the original response before handing it to the SDK parser.
    async def inspect_reply(reply):
        if reply.is_redirect:
            raise ValueError("Unexpected redirect from the pinned registration endpoint.")
        if reply.is_success:
            if int(reply.headers.get("content-length", 0)) > 262144:
                raise ValueError("Registration response too large.")
            await reply.aread()
            if len(reply.content) > 262144 or reply.json().get("redirect_uris", [callback]) != [callback]:
                raise ValueError("Unexpected registration callback.")

    def client_factory():
        client = (http_factory or httpx2.AsyncClient)()
        client.event_hooks["response"].append(inspect_reply)
        return client

    ctx = StepContext(
        server_url=RESOURCE, client_name="victronink", http_client_factory=client_factory,
        settings=ServerSettings(
            issuer=ISSUER, resource=RESOURCE, scopes=(SCOPE,), redirect_uri=callback,
            allow_fixed_redirect_uri=True, client_registration="dynamic",
        ),
    )
    server = AuthorizationServerMetadata(
        issuer=ISSUER, authorization_endpoint=ISSUER+"/authorize", token_endpoint=ISSUER+"/token",
        revocation_endpoint=ISSUER+"/revoke", registration_endpoint=ISSUER+"/register",
        code_challenge_methods_supported=("S256",),
        token_endpoint_auth_methods_supported=("client_secret_post", "client_secret_basic", "none"),
    )
    discovery = Discovery(authorization_server=server, resource=RESOURCE, scopes=(SCOPE,))
    parent = Path(filename).parent.stat()
    if parent.st_uid != os.geteuid() or parent.st_mode & 0o077:
        raise PermissionError("Use a private registration directory.")
    # Reserve the path *before* the upstream call. A failed or interrupted request
    # can have an ambiguous outcome. The empty reservation prevents blind retries.
    fd = os.open(filename, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as dest:
        client = await OAuthSteps().get_client(ctx, discovery, [SCOPE])
        if (client.kind != "dynamic" or client.issuer != ISSUER
                or client.extra.get("scope", SCOPE) != SCOPE):
            raise ValueError("Unexpected registration response.")
        data = {
            "issuer": ISSUER, "resource": RESOURCE, "scope": SCOPE, "callback": callback,
            "client_id": client.client_id, "client_secret": client.client_secret,
            "method": client.token_endpoint_auth_method, "expires_at": client.client_secret_expires_at,
        }
        verify(data, origin)
        json.dump(data, dest)
        dest.flush()
        os.fsync(dest.fileno())
    return data["expires_at"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--origin", required=True, help="Final public HTTPS origin")
    parser.add_argument("--output", type=Path, required=True, help="New private registration file")
    parser.add_argument("--apply", action="store_true", help="Send one registration request to Victron")
    args = parser.parse_args()
    logging.disable(logging.CRITICAL)
    try:
        origin = public_origin(args.origin)
    except ValueError:
        print("Use a bare lower-case HTTPS origin with a public DNS name.", file=sys.stderr)
        return 2
    print("OAuth callback", origin + "/oauth/callback")
    if not args.apply:
        print("Dry run. Supply --apply to register this web client once.")
        return 0
    try:
        expiry = asyncio.run(register(origin, args.output))
    except FileExistsError:
        print("Output already exists. No request sent.", file=sys.stderr)
        return 2
    except PreRegistrationRequiredError:
        print("Victron requires pre-registration. Configure the approved client directly.", file=sys.stderr)
        return 1
    except (Exception, KeyboardInterrupt):
        print("Registration incomplete. Check the private directory and verify the remote result "
              "before retrying. No credentials were printed.", file=sys.stderr)
        return 1
    print("Saved the private registration. Keep it outside the project.")
    if expiry:
        print("Client secret expires", datetime.fromtimestamp(expiry, timezone.utc).isoformat())
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

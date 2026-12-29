"""Read-only Victron transport. No interactive login is started by a device poll."""
from __future__ import annotations

from typing import Awaitable, Callable
from contextlib import asynccontextmanager, suppress
from dataclasses import dataclass
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
import json
import secrets
import time
from urllib.parse import parse_qs, urlparse

import httpx2 as httpx
from mcp.client import Client
from mcp.client.oauth import (
    AuthContext, AuthorizationServerMetadata, InMemoryOAuthStore, OAuthApp,
    OAuthError, OAuthUnavailableError, RegisteredClient, ServerSettings, StoreKey,
    StoredTokens,
)
from mcp.client.streamable_http import streamable_http_client

ISSUER = "https://mcp.victronenergy.com"
RESOURCE = ISSUER + "/mcp"
SCOPE = "vrm:read"
TOOLS = {"list_installations", "get_live_status", "get_energy_stats"}


class ProviderError(Exception):
    """Safe failure without leaking a provider exception, response or token."""

    def __init__(self, status=503, retry=60):
        self.status = status
        self.retry = retry


def retry_seconds(value):
    try:
        seconds = int(value)
    except (TypeError, ValueError):
        try:
            seconds = int(parsedate_to_datetime(value).timestamp() - time.time()) + 1
        except (ValueError, TypeError, AttributeError, OverflowError):
            return 120
    return max(60, seconds)


def unpack(result):
    if result.is_error:
        raise ProviderError()
    value = result.structured_content
    if value is None and len(result.content) == 1 and result.content[0].type == "text":
        value = json.loads(result.content[0].text)
    if not isinstance(value, dict):
        raise ProviderError()
    return value


@dataclass
class Challenge:
    location: str
    state: str
    complete: Callable[[str, str], Awaitable[dict]]


class Victron:
    """One encrypted SDK token record per grant, serialized by the service.

    Each operation reconstructs an isolated store. Only the SDK's original
    serialized token record enters the SQL transaction. Browser state has a
    separate lifetime and disappears when the corresponding session ends.
    """
    demo = False

    def __init__(self, origin, client_id, client_secret=None, method=None, *, http_factory=None):
        self.origin = origin
        self.http_factory = http_factory
        server = AuthorizationServerMetadata(
            issuer=ISSUER, authorization_endpoint=ISSUER + "/authorize",
            token_endpoint=ISSUER + "/token", revocation_endpoint=ISSUER + "/revoke",
            code_challenge_methods_supported=("S256",),
        )
        client = RegisteredClient(
            issuer=ISSUER, metadata=server, client_id=client_id, client_secret=client_secret,
            token_endpoint_auth_method=method or ("client_secret_basic" if client_secret else "none"),
        )
        self.settings = ServerSettings(
            client=client, issuer=ISSUER, resource=RESOURCE, scopes=(SCOPE,), token_timeout=8,
            redirect_uri=origin + "/oauth/callback", allow_fixed_redirect_uri=True,
        )

    async def _context(self, uid, record=None):
        store = InMemoryOAuthStore()
        app = OAuthApp("victronink", store=store, server_settings={RESOURCE: self.settings},
                       http_client_factory=self.http_factory)
        auth = app.auth(RESOURCE, user_id=uid)
        key = StoreKey(kind="tokens", context=AuthContext(server_url=RESOURCE, user_id=uid))
        if record:
            if StoredTokens.model_validate_json(record).context != key.context:
                raise ProviderError(403)
            await store.compare_and_set(key, None, record, None)
        return app, auth, store, key

    @staticmethod
    def token(grant):
        entry = StoredTokens.model_validate_json(grant["record"])
        t = entry.tokens
        if (entry.context.server_url != RESOURCE or entry.context.user_id != grant["uid"]
                or not t or t.scopes != (SCOPE,) or t.requested_scopes != (SCOPE,)
                or t.token_type.lower() != "bearer" or t.resource != RESOURCE
                or t.authorization_server.issuer != ISSUER
                or t.authorization_server.token_endpoint != ISSUER + "/token"
                or t.authorization_server.revocation_endpoint != ISSUER + "/revoke"):
            raise ProviderError(403)
        return t.access_token

    async def _checked(self, uid, auth, store, key):
        grant = {"uid": uid, "record": await store.get(key)}
        if not grant["record"]:
            raise ProviderError(403)
        try:
            self.token(grant)
        except ProviderError:
            with suppress(OAuthError):
                await auth.delete_tokens()
            raise
        return grant

    async def begin(self, session_id):
        uid = secrets.token_urlsafe(32)
        app, auth, store, key = await self._context(uid)
        pending = await auth.start_authorization(session_id=session_id)
        query = parse_qs(urlparse(pending.url).query)
        if (pending.url.split("?")[0] != ISSUER + "/authorize" or query.get("scope") != [SCOPE]
                or query.get("resource") != [RESOURCE] or query.get("code_challenge_method") != ["S256"]):
            raise ProviderError(403)

        async def complete(callback, received_session):
            try:
                await app.finish_authorization(callback, user_id=uid, session_id=received_session)
                return await self._checked(uid, auth, store, key)
            except OAuthUnavailableError as exc:
                raise ProviderError(503, max(60, int(exc.retry_after or 60))) from None
            except OAuthError:
                raise ProviderError(403) from None

        return Challenge(pending.url, pending.state, complete)

    async def renew(self, grant):
        self.token(grant)
        _, auth, store, key = await self._context(grant["uid"], grant["record"])
        try:
            await auth.get_access_token()
            return await self._checked(grant["uid"], auth, store, key)
        except OAuthUnavailableError as exc:
            raise ProviderError(503, max(60, int(exc.retry_after or 60))) from None
        except OAuthError:
            raise ProviderError(403) from None

    async def revoke(self, grant):
        _, auth, _, _ = await self._context(grant["uid"], grant["record"])
        if not await auth.delete_tokens(revoke=True):
            raise ProviderError()

    @asynccontextmanager
    async def tools(self, grant):
        failure = None

        async def inspect_reply(r):
            nonlocal failure
            if r.status_code in (401, 403):
                failure = ProviderError(403)
                raise failure
            if r.status_code == 429:
                failure = ProviderError(429, retry_seconds(r.headers.get("Retry-After")))
                raise failure

        try:
            async with httpx.AsyncClient(
                headers={"Authorization": "Bearer " + self.token(grant)},
                timeout=10, follow_redirects=False, event_hooks={"response": [inspect_reply]},
            ) as http:
                transport = streamable_http_client(RESOURCE, http_client=http)
                async with Client(transport, cache=None) as session:
                    async def call(name, args):
                        if name not in TOOLS:
                            raise ProviderError(403)
                        return unpack(await session.call_tool(name, args))
                    yield call
        except Exception:
            # AnyIO can group multiple transport errors. Never serialize them.
            raise failure or ProviderError() from None


async def installations(provider, grant):
    """Map only selectable installations, with bounded, non-repeating pagination."""
    sites, offset = {}, 0
    async with provider.tools(grant) as call:
        for _ in range(50):
            page = await call("list_installations", {"limit": 200, "offset": offset,
                                                    "include_status": False})
            for site in page["installations"]:
                key, name = site["id_site"], site["name"]
                if type(key) is not int or key <= 0 or not isinstance(name, str):
                    raise ProviderError()
                sites[key] = name[:120]
            new = page.get("next_offset")
            if new is None:
                return sites
            if type(new) is not int or new <= offset:
                raise ProviderError()
            offset = new
    raise ProviderError()


class Demo:
    """Local fixture provider. No outbound requests, OAuth or real credentials."""
    demo = True

    def __init__(self, origin):
        self.origin = origin

    async def begin(self, session_id):
        state = secrets.token_urlsafe(32)

        async def complete(callback, received_session):
            query = parse_qs(urlparse(callback).query)
            if (query.get("code") != ["demo"] or query.get("state") != [state]
                    or session_id != received_session):
                raise ProviderError(403)
            return {"demo": True}

        return Challenge(f"{self.origin}/oauth/callback?code=demo&state={state}",
                         state, complete)

    async def renew(self, grant):
        if grant != {"demo": True}:
            raise ProviderError(403)
        return grant

    async def revoke(self, grant):
        return None

    @asynccontextmanager
    async def tools(self, grant):
        from energy import demo_data
        await self.renew(grant)

        async def call(name, args):
            if name == "list_installations":
                return {"installations": [{"id_site": 1, "name": "Demo home"},
                                          {"id_site": 2, "name": "Demo cabin"}],
                        "next_offset": None}
            live, daily = demo_data(args["id_site"], now=datetime.now(timezone.utc))
            return {"get_live_status": live, "get_energy_stats": daily}[name]

        yield call

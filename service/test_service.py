"""Headless phone, reader and SDK tests using only offline data."""
from contextlib import asynccontextmanager
import asyncio
import re
import tempfile
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlparse

from cryptography.fernet import Fernet
import httpx2 as httpx

from main import Service, build, create_app, digest
from provider import Demo, ISSUER, RESOURCE, ProviderError, Victron, installations

ORIGIN = "http://127.0.0.1:8000"


def auth(token):
    return {"Authorization": "Bearer " + token}


def form_token(response):
    return {"csrf": re.search(r'name="csrf" value="([^"]+)"', response.text)[1]}


class Simulator(Demo):
    def __init__(self):
        super().__init__(ORIGIN)
        self.revoked = 0

    async def revoke(self, grant):
        self.revoked += 1


class PairTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.provider = Simulator()
        self.s = Service(self.provider, ":memory:", Fernet.generate_key())
        self.addCleanup(self.s.db.close)
        self.transport = httpx.ASGITransport(app=build(self.s))
        self.client = self.browser()

    def browser(self):
        client = httpx.AsyncClient(transport=self.transport, base_url=ORIGIN, follow_redirects=True)
        self.addAsyncCleanup(client.aclose)
        return client

    async def start(self):
        pairing = (await self.client.post("/v1/pairings")).json()
        self.assertRegex(pairing["code"], "^[0-9]{6}$")
        self.assertNotIn(pairing["poll_token"], pairing["phone_url"])
        self.assertEqual((pairing["interval"], pairing["expires_in"]), (5, 600))
        self.pairing = pairing
        self.path = "/v1/pairings/" + pairing["id"]
        self.poll = auth(pairing["poll_token"])
        self.assertEqual((await self.client.get(self.path, headers=self.poll)).json(),
                         {"status": "pending"})
        return await self.client.get(pairing["phone_url"])

    async def approve(self):
        screen = await self.start()
        self.assertIn(self.pairing["code"], screen.text)
        self.assertEqual(screen.headers["cache-control"], "no-store")
        self.assertIn("HttpOnly", screen.history[0].headers["set-cookie"])
        login = await self.client.post("/phone/connect", data=form_token(screen))
        self.assertIn("Demo home", login.text)
        form = form_token(login)
        rejected = await self.client.post("/phone/confirm", data=dict(form, choice=55))
        self.assertEqual(rejected.status_code, 400)
        confirm = await self.client.post("/phone/confirm", data=dict(form, choice=0))
        self.assertIn("Installation selected", confirm.text)
        self.assertEqual((await self.client.get(self.path, headers=self.poll)).json(),
                         {"status": "approved"})
        answer = await self.client.post(self.path + "/claim", headers=self.poll)
        token = answer.json()["reader_token"]
        self.reader = auth(token)
        self.assertEqual(answer.json(), (await self.client.post(self.path+"/claim",
                                                               headers=self.poll)).json())
        row = self.s.row(digest(self.pairing["id"]))
        self.assertNotIn(token.encode(), row["delivery"])
        self.assertNotIn(b"demo", row["credential"])
        self.assertEqual(digest(token), row["token"])

    async def active(self):
        await self.approve()
        response = await self.client.get("/v1/display", headers=self.reader)
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.json()["source"]["kind"], "demo")
        self.assertEqual(response.json()["site"]["name"], "Demo home")
        self.assertEqual((await self.client.post(self.path + "/claim",
                                                 headers=self.poll)).status_code, 401)
        self.assertIsNone(self.s.row(digest(self.pairing["id"]))["delivery"])
        return response.json()

    async def test_claim_then_reader_revoke(self):
        snap = await self.active()
        attempt = await self.client.get("/v1/display?id_site=2", headers=self.reader)
        self.assertEqual(snap["site"], attempt.json()["site"])
        self.assertEqual((await self.client.get("/v1/display", headers=self.poll)).status_code, 401)
        self.assertEqual((await self.client.delete("/v1/reader", headers=self.reader)).status_code, 204)
        self.assertEqual((await self.client.get("/v1/display", headers=self.reader)).status_code, 401)
        await self.s.cleanup()
        self.assertEqual(self.provider.revoked, 1)

    async def test_changed_site_and_link_replay(self):
        before = await self.active()
        link = (await self.client.post("/v1/reader/management-link", headers=self.reader)).json()
        page = await self.client.get(link["phone_url"])
        self.assertIn("Manage reader", page.text)
        self.assertEqual((await self.browser().get(link["phone_url"])).status_code, 410)
        login = await self.client.post("/phone/connect", data=form_token(page))
        result = await self.client.post("/phone/confirm", data=dict(form_token(login), choice=1))
        self.assertIn("Installation selected", result.text)
        after = (await self.client.get("/v1/display", headers=self.reader)).json()
        self.assertNotEqual(before["binding_revision"], after["binding_revision"])
        self.assertEqual(after["site"]["name"], "Demo cabin")
        link = (await self.client.post("/v1/reader/management-link", headers=self.reader)).json()
        form = form_token(await self.client.get(link["phone_url"]))
        result = await self.client.post("/phone/disconnect", data=form)
        self.assertIn("Reader disconnected", result.text)
        self.assertEqual((await self.client.get("/v1/display", headers=self.reader)).status_code, 401)

    async def test_cancel_and_reject_cross_reader(self):
        page = await self.start()
        bad = auth(self.pairing["code"])
        self.assertEqual((await self.client.get(self.path, headers=bad)).status_code, 401)
        self.assertEqual((await self.client.delete(self.path, headers=bad)).status_code, 401)
        self.assertEqual((await self.client.post(self.path+"/claim", headers=self.poll)).status_code, 409)
        csrf = form_token(page)
        denied = await self.client.post("/phone/connect", data=csrf, headers={"Origin": "https://example.org"})
        self.assertEqual(denied.status_code, 403)
        self.assertEqual((await self.client.post("/phone/connect", data={"csrf":"x"})).status_code, 403)
        self.assertEqual((await self.client.post("/phone/disconnect", data=csrf)).status_code, 403)
        other = self.browser()
        other_form = form_token(await other.get(self.pairing["phone_url"]))
        await self.client.post("/phone/connect", data=csrf)
        self.assertEqual((await other.post("/phone/connect", data=other_form)).status_code, 410)
        self.assertEqual((await self.client.delete(self.path, headers=self.poll)).status_code, 204)
        self.assertEqual((await self.client.get(self.path, headers=self.poll)).json()["status"], "denied")
        self.assertEqual((await self.client.post("/phone/confirm", data=dict(csrf, choice=0))).status_code, 410)
        await self.s.cleanup()
        self.assertEqual(self.provider.revoked, 1)

    async def test_approval_abandoned(self):
        await self.approve()
        self.s.db.execute("UPDATE readers SET expires=expires-601")
        self.assertEqual((await self.client.get("/v1/display", headers=self.reader)).status_code, 401)
        self.assertEqual((await self.client.post(self.path+"/claim", headers=self.poll)).status_code, 410)
        await self.s.cleanup()
        self.assertEqual(self.provider.revoked, 1)
        self.assertEqual((await self.client.get(self.path, headers=self.poll)).json()["status"], "expired")

    async def test_bad_callback_replay_and_late_callback(self):
        screen = await self.start()
        redirect = await self.client.post("/phone/connect", data=form_token(screen), follow_redirects=False)
        location = redirect.headers["location"]
        self.assertEqual((await self.client.get(location+"bad")).status_code, 400)
        self.assertEqual((await self.browser().get(location)).status_code, 410)
        self.assertEqual((await self.client.get(location)).status_code, 200)
        self.assertEqual((await self.client.get(location)).status_code, 400)
        screen = await self.start()
        redirect = await self.client.post("/phone/connect", data=form_token(screen), follow_redirects=False)
        self.s.sessions[digest(self.client.cookies.get("energy_session"))].expires = 0
        self.assertEqual((await self.client.get(redirect.headers["location"])).status_code, 410)

    async def test_denied_callback(self):
        screen = await self.start()
        redirect = await self.client.post("/phone/connect", data=form_token(screen), follow_redirects=False)
        location = redirect.headers["location"].replace("code=demo", "error=access_denied")
        self.assertIn("cancelled", (await self.client.get(location)).text)
        self.assertEqual((await self.client.get(self.path, headers=self.poll)).json()["status"], "denied")

    async def test_abuse_cap(self):
        for _ in range(12):
            self.assertEqual((await self.client.post("/v1/pairings")).status_code, 200)
        self.assertEqual((await self.client.post("/v1/pairings")).status_code, 429)

    async def test_grant_not_reused_by_another_reader(self):
        first = await self.active()
        old_reader = self.reader.copy()
        second = await self.active()
        self.assertNotEqual(first["binding_revision"], second["binding_revision"])
        self.assertEqual((await self.client.delete("/v1/reader", headers=old_reader)).status_code, 204)
        self.assertEqual((await self.client.get("/v1/display", headers=self.reader)).status_code, 200)


class ProviderTest(unittest.IsolatedAsyncioTestCase):
    async def test_sdk_pkce_and_refresh(self):
        requests = []

        async def fake_send(request):
            requests.append(request)
            return httpx.Response(200, json={"access_token": "example", "token_type":"Bearer",
                                            "refresh_token":"initial", "expires_in":1},
                                  request=request)

        provider = Victron("https://reader.example", "demo-id", "demo-secret",
                           http_factory=lambda: httpx.AsyncClient(transport=httpx.MockTransport(fake_send)))
        login = await provider.begin("test-session")
        query = parse_qs(urlparse(login.location).query)
        self.assertEqual(login.location.split("?")[0], ISSUER+"/authorize")
        self.assertEqual(query["scope"], ["vrm:read"])
        self.assertEqual(query["resource"], [RESOURCE])
        self.assertEqual(query["code_challenge_method"], ["S256"])
        self.assertNotIn("demo-secret", login.location)
        callback = f"https://reader.example/oauth/callback?code=code&state={login.state}"
        grant = await login.complete(callback, "test-session")
        self.assertNotIn("demo-secret", grant["record"])
        await asyncio.sleep(0.6)
        grant = await provider.renew(grant)
        self.assertEqual([str(r.url) for r in requests], [ISSUER+"/token"]*2)
        self.assertEqual(parse_qs(requests[0].content.decode())["resource"], [RESOURCE])
        self.assertIn("code_verifier", parse_qs(requests[0].content.decode()))
        await provider.revoke(grant)
        self.assertEqual(str(requests[-1].url), ISSUER+"/revoke")
        self.assertEqual(parse_qs(requests[1].content.decode())["grant_type"], ["refresh_token"])

    async def test_reject_scope_challenge(self):
        async def bad_scope(request):
            return httpx.Response(200, json={"access_token":"invalid", "scope":"vrm:read vrm:write"},
                                  request=request)

        provider = Victron("https://reader.example", "demo-id",
                           http_factory=lambda: httpx.AsyncClient(transport=httpx.MockTransport(bad_scope)))
        login = await provider.begin("test-session")
        with self.assertRaises(ProviderError) as error:
            callback = f"https://reader.example/oauth/callback?code=code&state={login.state}"
            await login.complete(callback, "test-session")
        self.assertEqual(error.exception.status, 403)

    async def test_pagination(self):
        class Paginated:
            @asynccontextmanager
            async def tools(self, grant):
                async def call(name, args):
                    key = args["offset"] + 1
                    return {"installations":[{"id_site":key, "name":str(key)}],
                            "next_offset":key if key < 3 else None}
                yield call

        self.assertEqual(await installations(Paginated(), {}), {1:"1", 2:"2", 3:"3"})

    def test_no_implicit_demo(self):
        for env in ({}, {"ENERGY_MODE":"demo", "ENERGY_ORIGIN":"https://reader.example"}):
            with patch.dict("os.environ", env, clear=True):
                with self.assertRaises(RuntimeError):
                    create_app()

    async def test_offline_mcp_wire_format(self):
        import json

        async def token(request):
            return httpx.Response(200, json={"access_token":"offline","expires_in":3600})
        provider = Victron("https://reader.example", "demo-id",
                           http_factory=lambda: httpx.AsyncClient(transport=httpx.MockTransport(token)))
        login = await provider.begin("test-session")
        callback = f"https://reader.example/oauth/callback?code=code&state={login.state}"
        grant = await login.complete(callback, "test-session")
        log = []

        def handler(request):
            self.assertEqual(str(request.url), RESOURCE)
            self.assertEqual(request.headers["authorization"], "Bearer offline")
            if request.method != "POST":
                return httpx.Response(405)
            message = json.loads(request.content)
            method = message["method"]
            log.append(method)
            if method == "notifications/initialized":
                return httpx.Response(202)
            if method == "server/discover":
                return httpx.Response(200, json={"jsonrpc":"2.0", "id":message["id"],
                                      "error":{"code":-32601, "message":"Unknown method"}})
            if method == "initialize":
                result = {
                    "protocolVersion": message["params"]["protocolVersion"],
                    "capabilities": {"tools": {}},
                    "serverInfo": {"name": "test", "version": "1"},
                }
            elif method == "tools/list":
                result = {"tools": [{"name": "list_installations", "inputSchema": {"type": "object"}}]}
            elif method == "tools/call":
                self.assertEqual(message["params"]["name"], "list_installations")
                result = {"content": [], "structuredContent": {"next_offset": None,
                          "installations": [{"id_site": 25, "name": "Offline mock"}]}}
            else:
                self.fail(method)
            return httpx.Response(200, json={"jsonrpc":"2.0", "id":message["id"], "result":result})

        client = httpx.AsyncClient
        def connection(**kw):
            return client(transport=httpx.MockTransport(handler), **kw)

        with patch("provider.httpx.AsyncClient", side_effect=connection):
            sites = await installations(provider, grant)
        self.assertEqual(sites, {25:"Offline mock"})
        self.assertEqual(log.count("tools/call"), 1)

    def test_key_check_and_persistence(self):
        with tempfile.TemporaryDirectory() as work:
            db = work + "/reader.sqlite3"
            key = Fernet.generate_key()
            service = Service(Simulator(), db, key)
            blob = service.seal({"payload": "private"})
            service.db.close()
            with self.assertRaises(RuntimeError):
                Service(Simulator(), db, Fernet.generate_key())
            again = Service(Simulator(), db, key)
            self.assertEqual(again.unseal(blob), {"payload": "private"})
            again.db.close()

    async def test_sdk_callback_bound_to_browser_and_issuer(self):
        def forbidden(*args, **kwargs):
            raise AssertionError("An untrusted callback reached the token endpoint")

        provider = Victron("https://reader.example", "demo-id", http_factory=forbidden)
        for mismatch in ("session", "issuer"):
            login = await provider.begin("initial-session")
            callback = f"https://reader.example/oauth/callback?code=code&state={login.state}"
            session = "initial-session"
            if mismatch == "issuer":
                callback += "&iss=https://other.example"
            else:
                session = "other-session"
            with self.assertRaises(ProviderError) as err:
                await login.complete(callback, session)
            self.assertEqual(err.exception.status, 403)

    async def test_provider_http_response_codes(self):
        async def token(request):
            return httpx.Response(200, json={"access_token":"offline", "expires_in":3600})

        provider = Victron("https://reader.example", "demo-id",
                           http_factory=lambda: httpx.AsyncClient(transport=httpx.MockTransport(token)))
        login = await provider.begin("test-session")
        callback = f"https://reader.example/oauth/callback?code=code&state={login.state}"
        grant = await login.complete(callback, "test-session")
        client = httpx.AsyncClient
        for status in (401, 403, 429):
            async def handler(request):
                return httpx.Response(status, headers={"Retry-After": "321"})

            def connection(**kw):
                return client(transport=httpx.MockTransport(handler), **kw)
            with patch("provider.httpx.AsyncClient", side_effect=connection):
                with self.assertRaises(ProviderError) as err:
                    await installations(provider, grant)
            self.assertEqual(err.exception.status, 429 if status == 429 else 403)
            if status == 429:
                self.assertEqual(err.exception.retry, 321)

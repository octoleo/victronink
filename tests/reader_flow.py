"""Exercise the actual Lua callbacks against FastAPI with an in-process test transport.

This exercises state transitions and HTTP payloads. Device radio, QR optics, e-ink,
TLS and the Victron consent page are outside this offline test.
"""
from pathlib import Path
import json
import re
import sys
import unittest
from contextlib import asynccontextmanager
from tempfile import TemporaryDirectory
from urllib.parse import parse_qs, urlparse
import httpx2

from cryptography.fernet import Fernet
from fastapi.testclient import TestClient
from lupa.lua55 import LuaRuntime, lua_type

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "service"))
from main import Service, build
from provider import Demo, Victron, ISSUER
from energy import demo_data
sys.path.insert(0, str(ROOT))
from prepare_reader import prepare

ORIGIN = "https://victronink.test"


def form(page):
    assert page.status_code == 200
    return {"csrf": re.search(r'name="csrf" value="([^"]+)"', page.text)[1]}


class ReaderTest(unittest.TestCase):
    def setUp(self):
        self.api = TestClient(build(Service(Demo(ORIGIN), ":memory:", Fernet.generate_key())),
                              base_url=ORIGIN)
        self.api.__enter__()
        self.addCleanup(self.api.__exit__, None, None, None)
        self.files = {}
        self.start()

    def start(self, touch=True, lock=False, locale="en", net=True):
        vm = self.vm = LuaRuntime(unpack_returned_tuples=True)
        g = self.g = vm.globals()
        reader_dir = getattr(self, "directory", ROOT / "reader")
        g.reader = reader_dir.as_posix()
        g.touch, g.lock, g.network = touch, lock, net
        g.translations = vm.table_from(dict(line.split("\t") for line in
            (reader_dir / "lang" / f"{locale}.tsv").read_text().splitlines() if line))
        g.read = self.files.get
        g.write = self.files.__setitem__
        g.remove = lambda k: self.files.pop(k, None)
        g.null = object()
        def cast(x):
            if x is None:
                return g.null
            if isinstance(x, dict):
                return vm.table_from({k: cast(v) for k, v in x.items()})
            if isinstance(x, list):
                return vm.table_from([cast(v) for v in x])
            return x

        def plain(x):
            if x is g.null:
                return None
            if lua_type(x) == "table":
                return {k: plain(v) for k, v in x.items()}
            return x
        g.encode = lambda x: json.dumps(plain(x), ensure_ascii=False, allow_nan=False)
        g.decode = lambda s: cast(json.loads(s))
        g.answer = ORIGIN
        vm.execute((ROOT/"tests/host.lua").read_text())
        vm.execute((reader_dir/("lock.lua" if lock else "index.lua")).read_text())
        g.on_load(g.ctx)
        self.draw()

    def draw(self):
        self.g.frame()
        self.labels = list(self.g.labels.values())

    def expects(self, *parts):
        for part in parts:
            self.assertTrue(any(part in s for s in self.labels), (part,self.labels))

    def tap(self,x,y):
        self.g.tap(x,y)
        self.draw()

    def key(self,k):
        status=self.g.key(k)
        self.draw()
        return status

    def transact(self, method, path):
        item = self.g.job
        self.assertIsNotNone(item)
        req = item.req
        self.assertEqual(req.method, method)
        self.assertTrue(req.url.startswith(ORIGIN+path), req.url)
        r = self.api.request(method, req.url, headers=dict(req.headers))
        self.assertIn(r.status_code, (200,204))
        self.g.reply(self.vm.table_from({
            "status":r.status_code,"ok":True,"headers": self.vm.table_from(dict(r.headers)),
            "body":r.text,"bytes":len(r.content),
        }))
        self.draw()
        return r.json() if r.content else {}

    def pair(self):
        self.expects("Connect VRM", "Sign in with Victron")
        self.assertNotIn("8.40",self.labels)
        self.assertIsNone(self.g.job)
        self.tap(210,525)
        p = self.transact("POST", "/v1/pairings")
        self.expects(p["code"])
        self.assertEqual(self.g.qr,p["phone_url"])
        login = self.api.get(self.g.qr)
        self.assertIn(p["code"], login.text)
        sites = self.api.post("/phone/connect", data=form(login))
        self.assertIn("Demo home", sites.text)
        done = self.api.post("/phone/confirm", data={**form(sites), "choice":0})
        self.assertEqual(done.status_code,200)
        self.g.advance(5)
        self.transact("GET", "/v1/pairings/")
        self.transact("POST","/v1/pairings/")
        self.transact("GET", "/v1/display")
        self.expects("Demo home","8.40","EXPORTING","42.6 kWh")

    def test_pro_pair_resume_manage_and_revoke(self):
        self.pair()
        self.start(lock=True,net=False)
        self.expects("Demo home","Unlock to view details")
        self.assertIsNone(self.g.job)
        self.assertNotIn("Settings",self.labels)
        self.start()
        self.expects("Demo home")
        self.g.advance(60)
        self.transact("GET","/v1/display")
        self.tap(320,745)
        self.g.answer="First house"
        self.tap(160,249)
        self.expects("First house")
        self.tap(150,525)
        self.transact("POST","/v1/reader/management-link")
        self.expects("Manage this reader")
        manage = self.api.get(self.g.qr)
        self.assertIn("Demo home",manage.text)
        change = self.api.post("/phone/connect", data=form(manage))
        self.api.post("/phone/confirm", data={**form(change), "choice":1}).raise_for_status()
        self.tap(250,745)
        self.key("back")
        self.g.advance(60)
        self.transact("GET","/v1/display")
        self.expects("Demo cabin")
        self.assertNotIn("First house",self.labels)
        self.tap(320,745)
        self.tap(220,590)
        self.expects("Disconnect reader")
        self.tap(360,695)
        self.transact("DELETE","/v1/reader")
        self.expects("Connect VRM")
        self.assertNotIn("connection-v1.json",self.files)
        self.start()
        self.expects("Connect VRM")
        self.assertNotIn("8.40",self.labels)

    def test_clean_reader_and_unpaired_lock(self):
        self.expects("victronink", "Connect VRM", "Set the pairing service address")
        self.assertNotIn("Demo data", self.labels)
        self.start(lock=True)
        self.expects("Unlock to connect")
        self.assertIsNone(self.g.job)
        self.assertNotIn("TODAY", self.labels)
        self.start(touch=False)
        self.key("ok")
        self.transact("POST", "/v1/pairings")
        self.key("back")
        self.transact("DELETE", "/v1/pairings/")
        self.expects("Connect VRM")
        self.assertNotIn("TODAY", self.labels)

    def test_pinned_reader_oauth_and_site_selection(self):
        # The actual web OAuth client runs here. Only external Victron requests
        # and the interactive approval on Victron's site are replaced.
        calls = []
        def exchange(request):
            self.assertEqual(str(request.url), ISSUER + "/token")
            body = parse_qs(request.content.decode())
            self.assertEqual(body["redirect_uri"], [ORIGIN + "/oauth/callback"])
            self.assertIn("code_verifier", body)
            return httpx2.Response(200, json={"access_token":"upstream-only", "token_type":"Bearer",
                                              "expires_in":3600, "refresh_token":"renewal-only"})
        provider = Victron(ORIGIN, "test-client", "server-only",
                           http_factory=lambda: httpx2.AsyncClient(transport=httpx2.MockTransport(exchange)))

        @asynccontextmanager
        async def readings(grant):
            self.assertEqual(provider.token(grant), "upstream-only")
            async def call(name, args):
                calls.append(name)
                if name == "list_installations":
                    return {"installations":[{"id_site":32,"name":"Test site"}]}
                self.assertEqual(args["id_site"], 32)
                live, day = demo_data(32)
                live.update(pv_power_w=3370, grid_power_w=1370)
                return {"get_live_status":live, "get_energy_stats":day}[name]
            yield call

        provider.tools = readings
        with TemporaryDirectory() as tmp, TestClient(
            build(Service(provider, ":memory:", Fernet.generate_key())), base_url=ORIGIN
        ) as client:
            self.api = client
            self.directory = Path(tmp) / "pilot"
            prepare(ORIGIN,self.directory)
            self.assertFalse((self.directory / "lib/demo.lua").exists())
            self.start()
            self.g.answer = None  # A pinned reader should never request a service URL.
            self.expects(ORIGIN, "Connect VRM")
            self.tap(230,520)
            pair = self.transact("POST", "/v1/pairings")
            self.expects(pair["code"])
            login = client.get(self.g.qr)
            self.assertIn("Connect Victron",login.text)
            self.assertNotIn("Try demo",login.text)
            redirect = client.post("/phone/connect",data=form(login),follow_redirects=False)
            self.assertEqual(redirect.status_code,303)
            location = redirect.headers["location"]
            self.assertEqual(location.split("?")[0],ISSUER + "/authorize")
            query = parse_qs(urlparse(location).query)
            self.assertEqual(query["scope"],["vrm:read"])
            sites = client.get("/oauth/callback",params={"state":query["state"][0],"code":"test-code","iss":ISSUER})
            self.assertIn("Test site",sites.text)
            client.post("/phone/confirm",data={**form(sites),"choice":0}).raise_for_status()
            self.g.advance(5)
            self.transact("GET","/v1/pairings/")
            self.transact("POST","/v1/pairings/")
            result = self.transact("GET","/v1/display")
            self.assertEqual(result["source"]["kind"],"victron_mcp")
            # Confirming a choice rechecks current access before binding the reader.
            self.assertEqual(calls,["list_installations","list_installations","get_live_status","get_energy_stats"])
            self.expects("Test site", "3.37", "IMPORTING", "Alarms --")
            self.assertNotIn("8.40", self.labels)
            self.assertNotIn("No alarms", self.labels)
            for secret in ("server-only", "upstream-only", "renewal-only"):
                self.assertNotIn(secret, json.dumps(self.files))
                self.assertNotIn(secret, json.dumps(result))

    def test_both_inputs_and_persistence(self):
        self.pair()
        for x,y,label in ((100,230,"DC solar"),(340,216,"Voltage"),(110,460,"Generator"),
                          (350,430,"DC system"),(80,751,"Inverter")):
            self.tap(x,y)
            self.expects(label)
            self.tap(35,29)
            self.expects("TODAY")
        self.start(touch=False)
        self.key("right"); self.key("ok"); self.expects("State of charge")
        self.assertTrue(self.key("back"))
        self.key("down"); self.key("ok"); self.expects("AC loads","AC output")
        self.key("back"); self.key("down"); self.key("ok"); self.expects("Keep dashboard awake")
        self.key("ok")
        self.assertTrue(self.g.sleeping)
        self.key("ok")
        self.assertFalse(self.g.sleeping)
        self.key("down"); self.key("ok")
        self.assertGreater(self.g.awake, 0)
        self.key("down"); self.g.answer="Garden"; self.key("ok")
        self.key("back"); self.expects("Garden")
        self.assertFalse(self.key("back"))
        self.start(locale="zh")
        self.expects("家庭能源","今日","Garden")
        self.assertGreater(self.g.awake,0)

    def test_invalid_service_and_cancellation(self):
        self.g.answer="http://victronink.test/v1"
        self.tap(220,525)
        self.expects("Enter an HTTPS origin")
        self.assertIsNone(self.g.job)
        self.g.answer=ORIGIN
        self.tap(220,525)
        p=self.transact("POST","/v1/pairings")
        self.key("back")
        self.transact("DELETE","/v1/pairings/")
        self.assertEqual(self.api.get(p["phone_url"]).status_code,410)
        self.assertIsNone(self.g.job)
        self.assertNotIn("connection-v1.json",self.files)

if __name__ == "__main__":
    unittest.main()

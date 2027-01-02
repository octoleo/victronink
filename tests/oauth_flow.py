"""Exercise the shipping QR reader against isolated OAuth and MCP replies."""
from base64 import urlsafe_b64encode
from hashlib import sha256
import json
from pathlib import Path
import shutil
import struct
import tempfile
import unittest
from urllib.parse import parse_qs

from reader_host import ROOT, ReaderHost

ORIGIN = "https://victronink.example.test"
VIC = "https://mcp.victronenergy.com"
CLIENT = "reader-test"
SESSION = "X" * 43
LOGIN, CACHE = "victron-login.bin", "victron-data.bin"
TOKEN = dict(access_token="synthetic-access", refresh_token="synthetic-renew", token_type="Bearer",
             expires_in=3600, scope="vrm:read")
HOME = {"name": "Home", "id_site": 35}
CABIN = {"name": "Cabin", "id_site": 12}
CODE = "one+use/only="


def challenge(s):
    return urlsafe_b64encode(sha256(s.encode()).digest()).decode().rstrip("=")


class OAuthBase(ReaderHost):
    epoch = 1709210096

    def setUp(self):
        self.directory = Path(self.enterContext(tempfile.TemporaryDirectory())) / "reader"
        shutil.copytree(ROOT / "reader", self.directory, ignore=shutil.ignore_patterns(".xtapp"))
        self.configure()
        self.version = json.loads((self.directory / "manifest.json").read_text())["version"]
        super().setUp()

    def configure(self, origin=ORIGIN, client=CLIENT):
        mod = f'return {{origin="{origin}",client_id="{client}"}}' if origin else "return {}"
        (self.directory / "lib/deployment.lua").write_text(mod)

    def req(self, url):
        self.assertIsNotNone(self.g.job, (url, self.labels))
        req = self.g.job.req
        self.assertEqual((req.url, req.method), (url, "POST"))
        self.assertTrue(req.headers["user-agent"].startswith(f"Victronink/{self.version} "))
        if url.startswith(ORIGIN):
            self.assertIsNone(req.headers.authorization)
            for private in ("synthetic-access", "synthetic-renew", "code_verifier"):
                self.assertNotIn(private, req.body)
        return req

    def respond(self, data=None, status=200, headers=None, **kwargs):
        body = data if isinstance(data, str) else json.dumps(data)
        res = dict(status=status, body=body, ok=True, headers=self.vm.table_from(headers or {}),
                   bytes=len(body.encode()))
        res.update(kwargs)
        self.g.reply(self.vm.table_from(res))
        self.draw()
        self.assertNotIn(TOKEN["access_token"], str(self.labels) + str(self.files))
        self.assertNotIn(TOKEN["refresh_token"], str(self.labels) + str(self.files))

    def pair(self):
        self.key("ok")
        return json.loads(self.req(ORIGIN + "/pair").body)

    def scan(self, **changes):
        self.challenges = self.pair()
        self.assertEqual(self.challenges["client_id"], CLIENT)
        p = dict(id=SESSION, phone_url=ORIGIN + "/p/" + SESSION, expires_in=600, match_code="001234")
        self.respond(dict(p, **changes), 201)

    def poll(self, seconds=4):
        self.g.advance(seconds)
        data = json.loads(self.req(ORIGIN + "/poll").body)
        self.assertEqual(challenge(data["poll_secret"]), self.challenges["poll_challenge"])
        return data

    def approval(self):
        self.scan()
        self.assertEqual(self.g.qr, ORIGIN + "/p/" + SESSION)
        self.expects("001 234", "Scan with your phone")
        self.assertEqual(self.poll()["id"], SESSION)
        self.respond({}, 202)
        self.poll()
        self.respond({"code": CODE})
        self.assertIsNone(self.g.qr)
        self.assertFalse(self.files)
        self.check_exchange()

    def check_exchange(self):
        form = parse_qs(self.req(VIC + "/token").body)
        verifier, = form.pop("code_verifier")
        self.assertEqual(challenge(verifier), self.challenges["code_challenge"])
        self.assertEqual(form, {"client_id": [CLIENT], "grant_type": ["authorization_code"],
                                "resource": [VIC + "/mcp"], "code": [CODE],
                                "redirect_uri": [ORIGIN + "/oauth/callback"]})

    def rpc(self, method, data=None, access=TOKEN["access_token"], **opts):
        req = self.req(VIC + "/mcp")
        self.assertEqual(req.headers.authorization, "Bearer " + access)
        body = json.loads(req.body)
        if method == "initialize":
            self.assertEqual(body["method"], method)
            self.assertEqual(body["params"]["clientInfo"], {"name": "Victronink", "version": self.version})
            self.respond({"jsonrpc": "2.0", "id": 1, "result": {"protocolVersion": "2025-11-25"}},
                         headers={"mcp-session-id": "synthetic-session"})
            notice = self.req(VIC + "/mcp")
            self.assertEqual(json.loads(notice.body)["method"], "notifications/initialized")
            self.respond("", 202)
            return
        self.assertEqual(body["params"]["name"], method)
        if method in ("get_live_status", "get_energy_stats") and data:
            self.assertEqual(body["params"]["arguments"]["id_site"], data["id_site"])
        self.assertEqual(req.headers["mcp-session-id"], "synthetic-session")
        self.respond({"jsonrpc": "2.0", "id": body["id"], "result": {"structuredContent": data}}, **opts)

    def sites(self, sites=None, token=TOKEN):
        self.respond(token)
        self.rpc("initialize", access=token["access_token"])
        self.rpc("list_installations", {"installations": [HOME] if sites is None else sites},
                 access=token["access_token"])

    def readings(self, site=HOME, access=TOKEN["access_token"], **extra):
        self.rpc("get_live_status", {"id_site": site["id_site"], "pv_power_w": 8400,
                 "grid_power_w": -4800, "battery_soc_percent": 86, "ac_loads_w": 2400,
                 "data_time": {"time_utc": "2024-02-29T12:34:56Z"}, **extra}, access=access)
        self.rpc("get_energy_stats", {"id_site": site["id_site"], "kind": "energy", "interval": "days",
                 "timezone": "UTC", "start": {"time_utc": "2024-02-29T00:00:00Z"},
                 "end": {"time_utc": "2024-02-29T12:34:56Z"},
                 "summary_kwh": {"solar_production": 42.6, "consumption": 17.8}}, access=access)
        self.assertIsNone(self.g.job)
        self.expects(site["name"], "8.40", "86%", "42.6 kWh")

    def paired(self, **changes):
        self.approval()
        self.sites(token=dict(TOKEN, **changes))
        self.readings()

    def error_in_settings(self, error):
        self.assertNotIn(error, " ".join(self.labels))
        self.tap(355, 742)
        self.expects("Settings", error)
        self.key("back")


class OAuthTests(OAuthBase):
    def test_brand_assets_and_header(self):
        manifest = json.loads((self.directory / "manifest.json").read_text())
        self.assertEqual(manifest["app_id"], "victronink")
        self.assertEqual(manifest["display_name"], "Victronink")
        self.assertEqual(set(manifest["display_names"].values()), {"Victronink"})
        for key, size in [(manifest["app_icon_s"], (88, 88)), (manifest["app_icon_l"], (200, 150)),
                          ("brand_header", (304, 36))]:
            data = (self.directory / "assets" / (key + ".png")).read_bytes()
            self.assertEqual(data[:8], b"\x89PNG\r\n\x1a\n")
            self.assertEqual(struct.unpack(">IIBBBBB", data[16:29]), (*size, 1, 0, 0, 0, 0))
        self.assertEqual(dict(self.g.images.brand_header), {"x": 16, "y": 30})
        self.paired()
        for options in ({}, {"lock": True, "net": False}, {"locale": "zh", "touch": False}):
            self.start(**options)
            self.assertEqual(dict(self.g.images.brand_header), {"x": 16, "y": 19})
            self.assertNotIn("HOME ENERGY", self.labels)
        self.vm.execute('ctx.package.image=function() return nil,"out_of_memory" end; require("lib.ink").init(ctx)')
        self.draw()
        self.expects("Victronink")

    def test_shipping_reader_matches_worker(self):
        # Use the actual shipped module instead of the fixture installed by setUp.
        module = "lib/deployment.lua"
        shutil.copyfile(ROOT / "reader" / module, self.directory / module)
        self.start()
        deployed = self.vm.execute((self.directory / module).read_text())
        worker = json.loads((ROOT / "worker/wrangler.json").read_text())
        self.assertEqual(deployed.origin, worker["vars"]["PAIRING_ORIGIN"])
        self.assertFalse(worker["workers_dev"])
        self.assertFalse(worker["preview_urls"])
        self.assertEqual(worker["routes"], [{
            "pattern": deployed.origin.removeprefix("https://"), "custom_domain": True,
            "enabled": True, "previews_enabled": True,
        }])
        self.expects("Show QR code")
        self.tap(200, 520)
        req = self.req(deployed.origin + "/pair")
        self.assertIsNone(req.headers.authorization)
        self.assertEqual(json.loads(req.body)["client_id"], worker["vars"]["CLIENT_ID"])

    def test_no_setup_no_keys_and_no_network(self):
        self.configure(None)
        self.start()
        self.expects("Pairing setup pending")
        self.tap(200, 521)
        self.expects("The app owner sets this up once.")
        self.key("back")
        self.assertIsNone(self.g.job)
        self.assertIsNone(self.g.prompt)
        self.assertFalse((self.directory / "docs/studio.configuration.json").exists())
        for path in self.directory.rglob("*.lua"):
            for forbidden in ("VRM_TOKEN", "vrmapi.victronenergy.com", "client_secret", "ctx.log:"):
                self.assertNotIn(forbidden, path.read_text(), path)

    def test_direct_access_resume_and_lock(self):
        self.expects("Show QR code")
        self.paired()
        self.assertIn(LOGIN, self.files)
        self.assertIn(CACHE, self.files)
        self.start(lock=True, net=False)
        self.expects("8.40", "86%")
        self.start(lock=True, epoch=self.epoch+68)
        self.rpc("initialize")
        self.readings()
        self.start(epoch=self.epoch+68)
        self.assertIsNone(self.g.job)
        self.expects("Home", "42.6 kWh")
        self.g.advance(60)
        self.rpc("initialize")
        self.readings()
        self.assertIsNone(self.g.prompt)

    def test_output_then_input_loads_on_dashboard_details_and_sleep(self):
        self.approval()
        self.sites()
        self.readings(attributes=[
            {"device": "System overview", "code": "i1", "value": "0 W"},
            {"device": "System overview", "code": "o1", "value": "2.40 kW"},
        ])

        def check_rows():
            start = self.labels.index("Essential")
            self.assertEqual(self.labels[start:start + 4], ["Essential", "2.40 kW", "Non-Essential", "0.00 kW"])

        check_rows()
        self.tap(310, 420)
        self.expects("AC loads", "Consumed")
        check_rows()
        self.start(lock=True, net=False, epoch=self.epoch + 40)
        check_rows()

    def test_nonessential_without_output_is_not_relabeled(self):
        self.approval()
        self.sites()
        self.readings(attributes=[{"device": "System overview", "code": "i1", "value": "275 W"}])
        for page in ("dashboard", "consumption"):
            if page == "consumption":
                self.tap(310, 420)
            self.assertNotIn("Essential", self.labels)
            self.assertEqual(self.labels[self.labels.index("Non-Essential") + 1], "275 W")

    def sparse_readings(self, **metrics):
        self.rpc("get_live_status", {"id_site": HOME["id_site"],
                 "data_time": {"time_utc": "2024-02-29T12:34:56Z"}, **metrics})
        self.rpc("get_energy_stats", {"id_site": HOME["id_site"], "kind": "energy", "interval": "days",
                 "timezone": "UTC", "start": {"time_utc": "2024-02-29T00:00:00Z"},
                 "end": {"time_utc": "2024-02-29T12:34:56Z"}, "summary_kwh": {"consumption": 0}})
        self.assertIsNone(self.g.job)
        self.assertNotIn("--", " ".join(self.labels))

    def test_touch_reflow_and_detail_cycle_with_zero_loads(self):
        self.approval()
        self.sites()
        self.sparse_readings(grid_power_w=0, ac_loads_w=0,
            attributes=[{"device": "System overview", "code": "i1", "value": "0 W"}])
        self.expects("GRID", "CONSUMPTION", "Non-Essential", "0.00 kW", "0.0 kWh")
        for label in ("SOLAR", "BATTERY", "Essential", "To grid", "From grid"):
            self.assertNotIn(label, self.labels)
        self.tap(400, 195)  # Grid spans the first row
        self.assertEqual(self.labels[0], "GRID")
        self.expects("CONSUMPTION")
        self.tap(360, 740)
        self.assertEqual(self.labels[0], "CONSUMPTION")
        self.expects("Non-Essential", "Summary")
        self.tap(360, 740)
        self.assertEqual(self.labels[0], "Details")
        self.expects("GRID")
        self.tap(360, 740)
        self.assertEqual(self.labels[0], "GRID")
        self.key("back")
        self.tap(80, 440)  # Consumption spans the second row
        self.assertEqual(self.labels[0], "CONSUMPTION")
        self.start(lock=True, net=False, epoch=self.epoch + 30)
        self.expects("GRID", "CONSUMPTION", "Non-Essential", "0.00 kW")
        for label in ("SOLAR", "BATTERY", "Details", "Settings", "Essential", "To grid", "From grid"):
            self.assertNotIn(label, self.labels)

    def test_classic_focus_tracks_reordered_cards_and_lost_readings(self):
        self.start(touch=False)
        self.approval()
        self.sites()
        self.sparse_readings(battery_soc_percent=0, grid_power_w=0, ac_loads_w=1500)
        self.key("ok")
        self.assertEqual(self.labels[0], "BATTERY")
        self.expects("0%")
        self.key("back")
        self.key("right")  # Grid now, still Grid after it moves to the first row
        self.g.advance(60)
        self.sparse_readings(grid_power_w=0, ac_loads_w=1500)
        self.key("ok")
        self.assertEqual(self.labels[0], "GRID")
        self.g.advance(60)
        self.sparse_readings(ac_loads_w=1500)
        self.assertEqual(self.labels[0], "Details")
        self.assertNotIn("GRID", self.labels)
        self.key("back")
        self.key("up")
        self.key("ok")
        self.assertEqual(self.labels[0], "CONSUMPTION")
        self.key("back")
        self.g.advance(60)
        self.sparse_readings(battery_soc_percent=0)
        self.key("ok")  # Previously focused Consumption has disappeared
        self.assertEqual(self.labels[0], "BATTERY")
        self.key("back")
        for key in ("down", "right", "ok"):
            self.key(key)
        self.expects("Refresh VRM")

    def test_summary_only_readings_do_not_open_empty_cards(self):
        self.approval()
        self.sites()
        self.sparse_readings(generator_power_w=0, dc_system_w=230)
        self.tap(120, 745)
        self.expects("Generator", "0.00 kW", "DC system", "+230 W", "Dashboard")
        for label in ("SOLAR", "BATTERY", "GRID", "CONSUMPTION"):
            self.assertNotIn(label, self.labels)
        self.tap(400, 740)
        self.expects("Settings")

    def test_installation_change_resets_display_before_first_reading(self):
        self.paired()
        self.tap(355, 742)
        self.g.answer = "Old alias"
        self.tap(100, 255)
        self.g.answer = "17.5"
        self.tap(100, 320)
        self.expects("Old alias", "17.5 kW")
        self.tap(165, 521)
        self.rpc("list_installations", {"installations": [HOME, CABIN]})
        self.tap(120, 215)
        self.respond("", 0, ok=False, err="no_network")
        self.respond("", 0, ok=False, err="no_network")
        self.tap(330, 610)
        self.expects("Cabin", "Automatic", "Unset")
        self.assertNotIn("Old alias", self.labels)
        self.assertNotIn("17.5 kW", self.labels)

    def test_solar_details_and_sleep_change_with_available_readings(self):
        self.approval()
        self.sites()
        self.readings(attributes=[
            {"device": "System overview", "code": code, "value": value}
            for code, value in (("Pi", "3200 W"), ("Pdc", "5200 W"), ("i1", "0 W"), ("o1", "2400 W"))
        ])
        self.expects("5.20 kW", "3.20 kW", "0.00 kW", "2.40 kW")
        self.tap(80, 196)
        self.expects("Total PV power", "DC solar", "AC solar", "Today")
        self.assertNotIn("Solar capacity", self.labels)
        self.assertNotIn("--", self.labels)
        self.key("back")
        self.start(lock=True, net=False, epoch=self.epoch+90)
        self.vm.execute("local now=ctx.clock.now; ctx.clock.now=function() "
                        "local t=now(); t.offset_minutes=120; return t end")
        self.draw()
        self.expects("As of 14:34", "Totals · 14:35", "5.20 kW", "3.20 kW", "42.6 kWh")
        for label in ("Details", "Settings", "Unlock to view details", "1 min refresh", "Saved data"):
            self.assertNotIn(label, " ".join(self.labels))
        self.assertIsNone(self.g.job)

    def test_solar_missing_channels_and_configured_capacity(self):
        self.paired()
        self.tap(80, 196)
        for label in ("DC solar", "AC solar", "Solar capacity", "--"):
            self.assertNotIn(label, self.labels)
        self.expects("8.40 kW", "42.6 kWh")
        self.key("back")
        self.tap(350, 753)
        self.g.answer="12.5"
        self.tap(150, 320)
        self.key("back")
        self.tap(80, 196)
        self.expects("Solar capacity", "12.5 kW")

    def test_countdown_tracks_request_deadline_without_extra_requests(self):
        self.paired()
        self.assertIn("01:00", self.labels)
        self.assertNotIn("Latest report", " ".join(self.labels))
        self.assertNotIn("72%", self.labels)
        self.assertEqual(self.g.images.brand_header.y, 19)
        for seconds in (*range(55, 0, -5), 4, 3, 2, 1):
            self.g.advance(5 if seconds >= 5 else 1)
            self.assertIsNone(self.g.job)
            self.draw()
            self.assertIn(f"00:{seconds:02d}", self.labels)
        self.g.advance(1)
        self.req(VIC + "/mcp")
        self.draw()
        self.expects("01:00")
        self.g.advance(5)
        self.draw()
        self.expects("00:55")
        self.readings()
        self.assertIn("00:55", self.labels)
        self.g.advance(54)
        self.assertIsNone(self.g.job)
        self.g.advance(1)
        self.readings()

    def test_offline_countdown_retries_and_recovers_without_login(self):
        self.paired()
        self.g.advance(60)
        for method in ("get_live_status", "get_energy_stats"):
            req = self.req(VIC + "/mcp")
            self.assertEqual(json.loads(req.body)["params"]["name"], method)
            self.respond("", 0, ok=False, err="no_network")
        for _ in range(2):
            self.expects("Totals · 12:35", "01:00", "42.6 kWh")
            self.error_in_settings("Reader offline")
            self.g.advance(55)
            self.assertIsNone(self.g.job)
            self.draw()
            self.expects("00:05")
            self.g.advance(5)
            self.assertEqual(json.loads(self.req(VIC + "/mcp").body)["method"], "initialize")
            self.respond("", 0, ok=False, err="no_network")
        self.g.advance(60)
        self.rpc("initialize")
        self.readings()
        self.assertIn("01:00", self.labels)
        self.assertNotIn("Reader offline", " ".join(self.labels))

    def test_refresh_vrm_button_reconnects_without_changing_site_or_login(self):
        self.paired()
        saved = self.files[LOGIN]
        self.g.advance(15)
        self.tap(347, 760)
        self.expects("Sign out", "Refresh VRM", "Home")
        self.tap(360, 752)
        job = self.g.job.req.body
        self.tap(360, 752)
        self.assertEqual(self.g.job.req.body, job)
        self.rpc("initialize")
        self.readings_from_settings()
        self.assertEqual(self.files[LOGIN], saved)
        self.key("back")
        self.expects("Home", "01:00", "47.1 kWh", "8.75")
        self.g.advance(59)
        self.assertIsNone(self.g.job)
        self.g.advance(1)
        self.readings()

    def readings_from_settings(self):
        self.rpc("get_live_status", {"id_site": HOME["id_site"], "pv_power_w": 8750,
                 "data_time": {"time_utc": "2024-02-29T12:35:00Z"}})
        self.rpc("get_energy_stats", {"id_site": HOME["id_site"], "kind": "energy",
                 "interval": "days", "timezone": "UTC", "start": {"time_utc": "2024-02-29T00:00:00Z"},
                 "end": {"time_utc": "2024-02-29T12:35:00Z"}, "summary_kwh": {"solar_production": 47.1}})
        self.expects("VRM refreshed")

    def test_classic_refresh_and_sign_out_then_another_account(self):
        self.start(touch=False)
        self.paired()
        for key in ("right", "down", "down", "ok", "up", "ok"):
            self.key(key)
        self.rpc("initialize")
        self.readings_from_settings()
        self.key("up")
        self.key("up")
        self.key("ok")
        self.expects("Sign out on this reader?")
        self.key("ok")  # Cancel is selected by default
        self.assertIn(LOGIN, self.files)
        self.key("ok")
        self.key("right")
        self.key("ok")
        self.req(VIC + "/revoke")
        self.assertFalse(self.files)
        self.respond("", 200)
        self.expects("Show QR code")
        self.approval()
        self.sites([CABIN], token=dict(TOKEN, access_token="second-login"))
        self.readings(CABIN, access="second-login")
        self.assertNotIn("Home", self.labels)

    def test_countdown_stops_in_menus_and_on_leave(self):
        self.paired()
        self.tap(85, 780)
        self.expects("Dashboard", "Latest report")
        self.vm.execute("paints=0; ctx.invalidate=function() paints=paints+1 end")
        self.g.advance(23)
        self.assertEqual(self.g.paints, 0)
        self.key("back")
        self.assertIn("00:37", self.labels)
        self.g.advance(7)
        self.assertEqual(self.g.paints, 3)
        self.draw()
        self.assertIn("00:30", self.labels)
        self.tap(330, 780)
        self.expects("Solar capacity")
        self.key("back")
        self.g.on_leave(self.g.ctx)
        paints = self.g.paints
        self.g.advance(80)
        self.assertEqual(self.g.paints, paints)
        self.assertIsNone(self.g.job)

    def test_countdown_resume_refreshes_overdue_readings(self):
        self.start(touch=False)
        self.paired()
        self.g.epoch += 70
        self.g.on_resume(self.g.ctx)
        self.req(VIC + "/mcp")
        self.readings()
        self.assertIn("01:00", self.labels)
        self.g.advance(60)
        self.req(VIC + "/mcp")

    def test_qr_rejects_modified_destination_or_invalid_session(self):
        for changes in ({"phone_url": "https://wrong.test/p/" + SESSION},
                        {"expires_in": 601}, {"match_code": "notnum"}, {"id": "wrong"}):
            self.scan(**changes)
            self.expects("Invalid login response")
            self.assertIsNone(self.g.qr)
            self.assertIsNone(self.g.job)

    def test_cancel_and_ignore_late_replies(self):
        self.scan()
        self.poll()
        cb = self.g.job.cb
        self.tap(180, 733)
        self.assertIsNone(self.g.qr)
        self.req(ORIGIN + "/cancel")
        self.respond("", 204)
        cb(self.g.ctx, self.vm.table_from({"ok": True}))
        self.g.advance(650)
        self.assertIsNone(self.g.job)
        self.assertFalse(self.files)
        self.expects("Show QR code")

    def test_denied_retry_and_local_expiry(self):
        self.scan()
        self.poll()
        self.respond({}, 403)
        self.expects("Access declined")
        self.scan(expires_in=6)
        self.poll()
        self.respond({}, 202)
        self.g.advance(2)
        self.draw()
        self.expects("New code", "QR code expired")
        self.assertIsNone(self.g.qr)
        self.assertFalse(self.files)

    def test_transient_poll_timeout_then_success(self):
        self.scan()
        self.poll()
        self.respond(ok=False, err="timeout", status=0)
        self.poll(8)
        self.respond({"code": CODE})
        self.check_exchange()

    def test_access_scope_and_malformed_credentials(self):
        for field, val in (("scope","vrm:read vrm:write"), ("expires_in", 0), ("token_type","Other"),
                           ("refresh_token",None), ("access_token","test\ninjection")):
            self.start()
            self.approval()
            self.respond(dict(TOKEN, **{field: val}))
            self.assertIsNone(self.g.job)
            self.assertFalse(self.files)

    def test_classic_site_selection_switch_and_cancel(self):
        self.start(touch=False)
        self.approval()
        self.sites([HOME, CABIN])
        self.expects("Choose installation", "Home", "Cabin")
        self.assertIsNone(self.g.job)
        self.assertFalse(self.files)
        self.key("down")
        self.key("ok")
        self.readings(CABIN)
        self.g.advance(60)
        self.readings(CABIN)
        self.start(lock=True, net=False, epoch=self.epoch+90)
        self.expects("Cabin", "Totals · 12:36")
        self.assertNotIn("Saved data", " ".join(self.labels))
        self.start(lock=True, epoch=self.epoch+128)
        self.rpc("initialize")
        self.readings(CABIN)
        self.start(touch=False, epoch=self.epoch+188)
        self.rpc("initialize")
        self.readings(CABIN)
        self.tap(355, 742)
        self.tap(165, 521)
        self.rpc("list_installations", {"installations": [HOME, CABIN]})
        self.key("back")
        self.key("back")
        self.expects("Cabin")
        self.tap(355, 742)
        self.tap(165, 521)
        self.rpc("initialize")
        self.rpc("list_installations", {"installations": [HOME, CABIN]})
        self.key("up")  # Starts on the selected Cabin
        self.key("ok")
        self.assertNotIn("Cabin", self.labels)
        self.assertNotIn("42.6 kWh", self.labels)
        self.readings()
        self.start(touch=False, epoch=self.epoch+248)
        self.rpc("initialize")
        self.readings()
        self.assertNotIn("Cabin", self.labels)

    def test_touch_selection_on_second_page_and_reordered_installations(self):
        sites = [dict(id_site=i, name=f"Site {i}") for i in range(1, 8)] + [CABIN]
        self.approval()
        self.sites(sites)
        self.tap(330, 725)
        self.expects("Cabin", "2 / 2")
        self.tap(130, 155)
        self.readings(CABIN)
        self.start(epoch=self.epoch+9)
        self.expects("Cabin")
        self.tap(355, 742)
        self.tap(165, 521)
        self.rpc("initialize")
        self.rpc("list_installations", {"installations": list(reversed(sites))})
        self.expects("Cabin", "1 / 2")
        self.key("back")
        self.key("back")
        self.g.advance(59)
        self.rpc("initialize")
        self.readings(CABIN)

    def test_manual_refresh_while_offline_keeps_saved_site_and_minute_timer(self):
        self.paired()
        self.start(net=False, epoch=self.epoch+20)
        self.tap(350, 750)
        self.tap(350, 750)
        self.expects("Network unavailable", "Home")
        self.key("back")
        self.expects("01:00", "Home", "42.6 kWh")
        self.g.advance(55)
        self.draw()
        self.expects("00:05")
        self.g.advance(5)
        self.draw()
        self.expects("01:00", "Home", "Totals · 12:35")
        self.error_in_settings("Network unavailable")
        self.assertIn(LOGIN, self.files)

    def test_automatic_renewal_and_rotated_refresh(self):
        self.paired(expires_in=80)
        self.g.advance(60)
        form = parse_qs(self.req(VIC + "/token").body)
        self.assertEqual(form, {"client_id":[CLIENT], "grant_type":["refresh_token"],
                                "resource":[VIC + "/mcp"], "refresh_token":["synthetic-renew"]})
        self.respond(dict(TOKEN, access_token="rotated", refresh_token="next", expires_in=90))
        self.rpc("initialize", access="rotated")
        self.readings(access="rotated")
        self.start(lock=True, epoch=self.epoch+128)
        self.assertEqual(parse_qs(self.req(VIC + "/token").body)["refresh_token"], ["next"])
        self.respond({"error":"invalid_grant"},400)
        self.assertNotIn(LOGIN,self.files)
        self.assertNotIn(CACHE,self.files)
        self.expects("Unlock to connect")

    def test_unauthorized_retries_once_and_rejects_invalid_grant(self):
        self.paired()
        self.g.advance(60)
        self.respond({},401)
        self.req(VIC + "/token")
        self.respond({k:v for k,v in TOKEN.items() if k!="refresh_token"})
        self.rpc("initialize")
        self.respond({},401)
        self.assertIsNone(self.g.job)
        self.assertNotIn(LOGIN, self.files)
        self.expects("Sign in again")

    def test_no_login_saved_when_switched_off(self):
        self.tap(150,609)
        self.tap(150,590)
        self.key("back")
        self.paired()
        self.assertNotIn(LOGIN, self.files)
        self.assertNotIn(CACHE, self.files)
        self.assertFalse(self.files)
        self.start()
        self.expects("Show QR code")
        self.assertIsNone(self.g.job)

    def test_corrupt_storage_and_worker_change(self):
        self.paired()
        old=self.files[LOGIN]
        self.files[LOGIN]=old[:-2]+"ab" if old[-2:]!="ab" else old[:-2]+"ff"
        self.start()
        self.expects("Sign in again")
        self.files[LOGIN]=old
        self.configure(client="different")
        self.start()
        self.expects("Sign in again")
        self.assertIsNone(self.g.job)

    def test_temporary_storage_failure_during_renewal(self):
        self.paired(expires_in=80)
        old = self.files[LOGIN]
        self.g.advance(60)
        self.vm.execute('put=ctx.storage.write; ctx.storage.write=function(_,k,...) '
                        'if k=="victron-login.bin" then return nil,"io_error" end '
                        'return put(ctx.storage,k,...) end')
        self.respond(dict(TOKEN, refresh_token="replacement"))
        self.error_in_settings("Check reader storage")
        self.assertEqual(old, self.files[LOGIN])
        self.vm.execute('ctx.storage.write=put')
        self.g.advance(60)
        self.assertNotEqual(old, self.files[LOGIN])
        self.rpc("initialize")
        self.readings()

    def test_explicit_permission_loss_hides_readings(self):
        self.paired()
        self.g.advance(60)
        self.respond({},403)
        self.assertFalse(self.files)
        self.expects("VRM access denied", "Show QR code")

    def test_retry_after_and_cache_survive_restart(self):
        self.paired()
        self.g.advance(60)
        self.respond({},429,{"retry-after":"300"})
        self.expects("Totals · 12:35", "05:00")
        self.error_in_settings("VRM busy")
        self.start(epoch=self.epoch+367)
        self.expects("Totals · 12:35", "Home", "00:01")
        self.error_in_settings("VRM busy")
        self.assertIsNone(self.g.job)
        self.g.advance(1)
        self.rpc("initialize")
        self.readings()

    def test_cancel_chinese_qr_login_with_back_button(self):
        self.start(locale="zh",touch=False)
        self.expects("显示二维码")
        self.scan()
        self.expects("请使用手机扫码")
        self.key("back")
        self.req(ORIGIN + "/cancel")

    def test_disconnect_wipes_even_if_revoke_fails(self):
        self.paired()
        self.tap(355,742)
        self.tap(100,591)
        self.tap(345,698)
        self.assertFalse(self.files)
        req=self.req(VIC + "/revoke")
        self.assertEqual(parse_qs(req.body)["token"],["synthetic-renew"])
        self.respond({},503)
        self.expects("Check access in VRM")
        self.start()
        self.assertIsNone(self.g.job)
        self.expects("Show QR code")


if __name__ == "__main__":
    unittest.main()

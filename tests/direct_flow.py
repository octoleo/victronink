"""Run the legacy XTApp entry points with synthetic VRM v2 HTTP responses."""
import hashlib
import json
from pathlib import Path
import shutil
import struct
import sys
from tempfile import TemporaryDirectory
import unittest
from urllib.parse import parse_qs, urlsplit

from reader_host import ReaderHost, ROOT

sys.path.insert(0, str(ROOT))
from legacy.build import build

TOKEN = "synthetic-fixture.1234_+/=-"
BASE = "https://vrmapi.victronenergy.com/v2"
AUTH, CACHE = "vrm-auth.json", "vrm-readings.json"
EPOCH, MIDNIGHT = 1709210096, 1709157600   # 2024-02-29, UTC+2
SITES = "/users/12/installations"
ME = {"user": {"id": 12, "email": "omit@example.invalid"}}
HOME = {"idSite": 35, "name": "Home", "identifier": "private-identifier"}
DAILY = {"totals": {"total_solar_yield": 42.6, "total_consumption": 17.8,
                    "grid_history_from": 1.2, "grid_history_to": 18.4}}


def live(site=HOME, timestamp=EPOCH, **fields):
    data = dict(site, timezone_offset=7200, pvMax=10000, last_timestamp=timestamp,
                alarm=False, extended=[
                    {"code": "bs", "rawValue": "86"},
                    {"code": "bst", "textValue": "charging", "rawValue": None},
                    {"code": "solar_yield", "rawValue": 8400},
                    {"code": "consumption", "rawValue": 2400},
                    {"code": "from_to_grid", "rawValue": -4800},
                    {"code": "bp", "rawValue": 1200},
                    {"code": "bc", "rawValue": "22.6"},
                    {"code": "bv", "rawValue": "53.2"},
                ])
    data.update(fields)
    return {"records": [data]}


class DirectReader(ReaderHost):
    epoch = EPOCH
    answer = TOKEN

    def setUp(self):
        self.base = self.directory = Path(self.enterContext(TemporaryDirectory())) / "reader"
        build(self.base)
        super().setUp()

    def request(self, path, **query):
        self.assertIsNotNone(self.g.job, (path, self.labels))
        req = self.g.job.req
        self.assertEqual(req.method, "GET")
        self.assertIsNone(req.body)
        self.assertEqual(req.url.split("?")[0], BASE + path)
        self.assertEqual(parse_qs(urlsplit(req.url).query),
                         {k: [str(v)] for k, v in query.items()})
        self.assertEqual(dict(req.headers), {"accept": "application/json",
                                             "x-authorization": "Token " + TOKEN})
        self.assertNotIn(TOKEN, req.url)
        return req

    def respond(self, data=None, status=200, headers=None, **overrides):
        body = data if isinstance(data, str) else json.dumps({"success": True, **(data or {})})
        result = dict(status=status, ok=True, body=body, bytes=len(body.encode()),
                      headers=self.vm.table_from(headers or {}))
        result.update(overrides)
        self.g.reply(self.vm.table_from(result))
        self.draw()
        self.assertNotIn(TOKEN, str(self.labels))

    def account(self, sites=None):
        self.request("/users/me")
        self.respond(ME)
        self.request(SITES)
        self.respond({"records": [HOME] if sites is None else sites})

    def power(self, site=HOME, **fields):
        self.request(SITES, extended=1, idSite=site["idSite"])
        self.respond(live(site, **fields))

    def daily(self, site=35, now=EPOCH, start=MIDNIGHT, data=DAILY):
        self.request(f"/installations/{site}/stats", type="live_feed", interval="days",
                     start=start, end=now)
        self.respond(data)
        self.assertIsNone(self.g.job)

    def paired(self):
        self.tap(215, 525)
        self.account()
        self.power()
        self.daily()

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

    def configure(self, value=TOKEN, **options):
        """Run a disposable copy with the declared Studio string substitution."""
        root = self.base
        spec = json.loads((root / "docs/studio.configuration.json").read_text())
        field, = spec["configurationFields"]
        injection, = spec["configurationInjections"]
        self.assertEqual(field["key"], "VRM_TOKEN")
        self.assertEqual(field["label"], "VRM access token")
        self.assertEqual(field["type"], "secret")
        self.assertIs(field["required"], False)
        self.assertNotIn("default", field)
        self.assertEqual(injection["key"], field["key"])
        marker = injection["marker"]
        self.assertEqual(marker, "__APP_CONFIG_VRM_TOKEN__")
        self.directory = Path(self.enterContext(TemporaryDirectory())) / "reader"
        shutil.copytree(root, self.directory, ignore=shutil.ignore_patterns(".xtapp"))
        target = self.directory / injection["file"]
        source = target.read_text()
        self.assertEqual(source.count(f'"{marker}"'), 1)
        escaped = value.replace("\\", "\\\\").replace('"', '\\"')
        target.write_text(source.replace(marker, escaped, 1))
        self.start(**options)
        self.assertIsNone(self.g.prompt)
        self.assertNotIn(TOKEN, str(self.labels))

    def test_blank_studio_field_preserves_manually_connected_reader(self):
        self.paired()
        auth = self.files[AUTH]
        self.configure("")
        self.expects("Home", "8.40", "42.6 kWh")
        self.assertEqual(self.files[AUTH], auth)
        self.assertIsNone(self.g.job)
        self.g.advance(60)
        self.power(timestamp=EPOCH+60)

    def test_configured_autostart_resume_and_lock(self):
        self.configure("  " + TOKEN + "  ")
        self.expects("Connecting...", "Token supplied by Studio")
        self.assertNotIn("Enter VRM token", self.labels)
        self.account()
        self.power()
        self.daily()
        self.expects("Home", "86%", "42.6 kWh")
        self.assertNotIn(TOKEN, str(self.files))
        self.assertEqual(json.loads(self.files[AUTH]), {
            "configId": hashlib.sha256(TOKEN.encode()).hexdigest(), "user": 12, "site": 35})
        self.start()
        self.expects("Home", "8.40")
        self.assertIsNone(self.g.job)
        self.start(lock=True, epoch=EPOCH+60)
        self.power(timestamp=EPOCH+60)
        self.expects("Home", "86%")
        self.assertNotIn(TOKEN, str(self.files))

    def test_configured_classic_cancel_retry_and_select(self):
        self.configure(touch=False)
        cabin = {"idSite": 49, "name": "Cabin"}
        self.account([HOME, cabin])
        self.expects("Choose installation", "Cabin")
        self.key("back")
        self.assertNotIn(AUTH, self.files)
        self.key("ok")
        self.assertIsNone(self.g.prompt)
        self.account([HOME, cabin])
        self.key("down")
        self.key("ok")
        self.power(cabin)
        self.daily(49)
        self.start(touch=False)
        self.expects("Cabin", "86%")
        self.assertNotIn(TOKEN, str(self.files))

    def test_configured_rejection_and_retry_no_keyboard(self):
        self.configure()
        self.request("/users/me")
        self.respond({"errors": TOKEN}, status=401)
        self.expects("Token rejected by VRM", "Change the token in Studio.", "Try again")
        self.assertFalse(self.files)
        self.tap(200, 520)
        self.assertIsNone(self.g.prompt)
        self.request("/users/me")
        self.respond(ok=False, err="no_network")
        self.expects("Reader offline")
        self.tap(200, 520)
        self.account()
        self.power()
        self.daily()
        self.g.advance(60)
        self.respond(status=403)
        self.expects("VRM access denied")
        self.start()
        self.assertIsNone(self.g.job)
        self.assertNotIn(CACHE, self.files)
        self.assertNotIn(TOKEN, str(self.files))

    def test_configured_disconnect_stays_disconnected(self):
        self.configure()
        self.account()
        self.power()
        self.daily()
        self.tap(355, 742)
        self.tap(150, 589)
        self.expects("The app keeps the token.")
        self.tap(360, 694)
        self.assertNotIn(CACHE, self.files)
        self.assertNotIn(TOKEN, str(self.files))
        self.start(lock=True)
        self.expects("Unlock to connect")
        self.assertIsNone(self.g.job)
        self.start()
        self.expects("Connect VRM")
        self.assertIsNone(self.g.job)
        self.tap(200, 520)
        self.request("/users/me")
        self.assertIsNone(self.g.prompt)

    def test_configured_token_replacement_and_removal_isolate_cache(self):
        self.configure()
        self.account()
        self.power()
        self.daily()
        self.tap(355, 742)
        self.g.answer = "Private alias"
        self.tap(180, 250)
        self.expects("Private alias")
        replacement = 'another-token+"\\'
        self.configure(replacement, lock=True, epoch=EPOCH+100)
        self.assertNotIn("Home", self.labels)
        self.assertIsNone(self.g.job)
        self.start()
        self.assertNotIn("Home", self.labels)
        self.assertEqual(self.g.job.req.url, BASE + "/users/me")
        self.assertEqual(self.g.job.req.headers["x-authorization"], "Token " + replacement)
        self.respond(status=401)
        self.assertNotIn("Home", self.labels)
        self.assertNotIn(replacement, str(self.files))
        self.tap(200, 605)
        self.expects("Automatic", "Studio")
        self.assertNotIn("Private alias", self.labels)
        self.tap(150, 589)
        self.expects("Change the token in Studio.")
        self.assertIsNone(self.g.prompt)
        self.configure("")
        self.expects("Enter VRM token")
        self.assertIsNone(self.g.job)
        self.assertNotIn("Home", self.labels)

    def test_configured_supersedes_manual_token(self):
        self.paired()
        self.configure()
        self.assertNotIn("Home", self.labels)
        self.account()
        self.power()
        self.daily()
        self.assertNotIn(TOKEN, str(self.files))

    def test_configured_invalid_paste_never_sent(self):
        for value in ("Token " + TOKEN, "https://example.org", "x"*257):
            with self.subTest(value=value):
                self.configure(value)
                self.expects("Enter a valid VRM token", "Change the token in Studio.")
                self.assertIsNone(self.g.job)
                self.assertFalse(self.files)

    def test_clean_start_masked_prompt_and_cancel(self):
        self.expects("Enter VRM token", "Never enter your VRM password")
        self.assertIsNone(self.g.job)
        self.assertNotIn("TODAY", self.labels)
        self.g.answer = None
        self.tap(215, 525)
        prompt = self.g.prompt
        self.assertEqual((prompt.secret, prompt.text, prompt.max_bytes), (True, "", 256))
        self.assertIsNone(self.g.job)
        self.assertFalse(self.files)
        self.start(lock=True, net=False)
        self.expects("Unlock to connect")
        self.assertIsNone(self.g.job)

    def test_validation_rejects_invalid_input_locally(self):
        for value in ["  ", "token\r\nX-Test: false", "https://example.org", "x"*257, "my password"]:
            with self.subTest(value=value):
                self.g.answer = value
                self.tap(100, 525)
                self.expects("Enter a valid VRM token")
                self.assertIsNone(self.g.job)
                self.assertFalse(self.files)

    def test_auto_select_persistence_and_private_data(self):
        self.g.answer = "  " + TOKEN + "\n"
        self.paired()
        self.expects("Home", "8.40", "86%", "+1.20 kW", "Charging", "EXPORTING", "2.40",
                     "42.6 kWh", "17.8 kWh", "1.2 kWh", "18.4 kWh", "Just now")
        self.assertNotIn("No alarms", self.labels)
        self.assertEqual(json.loads(self.files[AUTH]), {"key": TOKEN, "user": 12, "site": 35})
        self.assertEqual([k for k, v in self.files.items() if TOKEN in v], [AUTH])
        for private in ("private-identifier", "omit@example.invalid", "rawValue"):
            self.assertNotIn(private, str(self.files))
        self.start()
        self.assertIsNone(self.g.job)
        self.expects("Home", "42.6 kWh")
        self.tap(165, 195)
        self.expects("10 kW", "Total PV power")
        self.key("back")
        self.tap(85, 749)
        self.expects("2024-02-29 12:34:56 UTC")
        self.start(locale="zh")
        self.assertIsNotNone(self.g.images.brand_header)
        self.expects("今日")

    def test_multiple_sites_classic_pages_and_cancel(self):
        self.start(touch=False)
        sites = [dict(idSite=i, name="Cabin "+str(i)) for i in range(1, 10)]
        self.key("ok")
        self.account(sites)
        self.expects("Choose installation", "Cabin 7", "1 / 2")
        self.assertNotIn(AUTH, self.files)
        self.key("up")
        self.key("ok")
        self.expects("Cabin 9", "2 / 2")
        self.key("back")
        self.assertNotIn(AUTH, self.files)
        self.key("ok")
        self.account(sites)
        self.key("up")
        self.key("ok")
        self.key("down")
        self.key("ok")
        self.power(sites[-1])
        self.daily(9)
        self.expects("Cabin 9")
        self.key("right")
        self.key("ok")
        self.expects("Voltage")
        self.key("back")
        self.key("down")
        self.key("ok")
        self.expects("AC output")

    def test_switch_site_clears_prior_cache_and_preferences(self):
        self.paired()
        self.tap(365, 745)
        self.g.answer = "House alias"
        self.tap(180, 250)
        self.tap(240, 510)
        self.request(SITES)
        cabin = {"idSite": 49, "name": "Cabin"}
        self.respond({"records": [HOME, cabin]})
        self.tap(130, 215)
        self.assertNotIn("Home", str(self.labels))
        self.assertNotIn(CACHE, self.files)
        self.power(cabin, pvMax=4000)
        self.daily(49, data={"totals": {"grid_history_to": 0}})
        self.expects("Cabin", "4 kW", "0.0 kWh")
        self.assertNotIn("House alias", str(self.files))
        self.assertNotIn("42.6 kWh", self.labels)

    def test_empty_and_invalid_accounts(self):
        self.tap(200, 520)
        self.account([])
        self.expects("No installations found")
        self.assertNotIn(AUTH, self.files)
        self.tap(200, 520)
        self.respond({"user": {"id": "12/invalid"}})
        self.expects("Invalid VRM response")
        self.assertIsNone(self.g.job)
        self.assertNotIn(AUTH, self.files)

    def test_retry_avoids_retyping_and_obeys_rate_limit(self):
        self.tap(200, 520)
        self.respond(status=429, headers={"retry-after": "99"})
        self.expects("VRM busy", "Try again")
        self.assertFalse(self.files)
        self.g.answer = None
        self.tap(200, 520)
        self.assertIsNone(self.g.job)
        self.g.advance(99)
        self.tap(200, 520)
        self.account()
        self.power()
        self.daily(now=EPOCH+99)

    def test_rejected_and_revoked_tokens(self):
        self.tap(200, 520)
        self.respond({"success": False, "errors": TOKEN}, status=401)
        self.expects("Token rejected", "Enter VRM token")
        self.assertFalse(self.files)
        self.paired()
        self.g.advance(60)
        self.respond({"success": False, "errors": TOKEN}, status=403)
        self.expects("VRM access denied")
        self.assertNotIn(AUTH, self.files)
        self.assertNotIn(CACHE, self.files)
        self.start()
        self.assertNotIn("TODAY", self.labels)
        self.assertIsNone(self.g.job)

    def test_offline_cache_and_sleep_budget(self):
        self.paired()
        self.start(lock=True, net=False, epoch=EPOCH+300)
        self.expects("Home", "5 min ago", "Unlock to view details")
        self.assertIsNone(self.g.job)
        self.start(lock=True, epoch=EPOCH+900)
        budget = self.g.job.req.timeout_ms
        self.power(timestamp=EPOCH+900)
        budget += self.g.job.req.timeout_ms
        self.assertLess(budget, 28000)
        self.daily(now=EPOCH+900)
        self.start(epoch=EPOCH+960)
        self.respond(ok=False, err="no_network")
        self.expects("Reader offline", "Home", "1 min ago")
        self.g.advance(60)
        self.power(timestamp=EPOCH+1020)
        self.expects("Just now")

    def test_no_overlapping_requests_and_15_minute_totals(self):
        self.paired()
        for minute in range(1, 16):
            self.g.advance(59)
            self.assertIsNone(self.g.job)
            self.g.advance(1)
            self.power(timestamp=EPOCH+minute*60)
        self.daily(now=EPOCH+900)
        self.g.advance(60)
        self.respond(status=429, headers={"retry-after": "300"})
        self.expects("VRM busy")
        self.start(epoch=EPOCH+1259)
        self.assertIsNone(self.g.job)
        self.g.advance(1)
        self.power()
        self.assertIsNone(self.g.job)

    def test_never_show_yesterday_as_today(self):
        self.paired()
        tomorrow = MIDNIGHT+86400
        self.start(lock=True, net=False, epoch=tomorrow)
        self.assertNotIn("42.6 kWh", self.labels)
        self.start(epoch=tomorrow+10)
        self.power(timestamp=tomorrow+10)
        self.daily(now=tomorrow+10, start=tomorrow, data={"totals": {"total_consumption": 0}})
        self.expects("0.0 kWh")
        self.assertNotIn("42.6 kWh", self.labels)

    def test_stats_failure_does_not_discard_power(self):
        self.tap(190, 520)
        self.account()
        self.power()
        self.respond(status=503)
        self.expects("Home", "86%", "EXPORTING", "--")
        self.g.advance(60)
        self.power()
        self.daily(now=EPOCH+60)
        self.expects("42.6 kWh")

    def test_malformed_and_oversized_response_keep_last_snapshot(self):
        self.paired()
        for i, (body, extra) in enumerate([
            ("{", {}), (live(), {"bytes": 3}), (live(), {"bytes": 143000, "err": "limit_exceeded"}),
            (live({"idSite": 38, "name": "Other"}), {}), ({"records": [{"idSite": 35}]}, {})
        ]):
            with self.subTest(i=i):
                self.start(epoch=EPOCH+1000*(i+1))
                self.respond(body, **extra)
                self.expects("Home", "86%", "VRM response")
                self.assertNotIn("Other", self.labels)
                self.assertIsNone(self.g.job)

    def test_stats_permission_independent_of_live_permission(self):
        self.tap(200, 520)
        self.account()
        self.power()
        self.respond(status=403)
        self.expects("Home", "86%")
        self.assertIn(AUTH, self.files)
        self.g.advance(60)
        self.power()
        self.assertIsNone(self.g.job)
        self.start(epoch=EPOCH+900)
        self.power()
        self.respond(status=401)
        self.expects("Token rejected")
        self.assertFalse(self.files)

    def test_unexpected_site_list_keeps_working_account(self):
        self.paired()
        self.tap(365, 745)
        self.tap(240, 510)
        self.respond({"records": {"malformed": True}})
        self.expects("Invalid VRM response")
        self.key("back")
        self.expects("Home", "86%")
        self.assertIn(AUTH, self.files)

    def test_rate_limit_shared_by_discovery_and_refresh(self):
        self.paired()
        self.g.advance(60)
        self.respond(status=429, headers={"retry-after": "90"})
        self.tap(365, 745)
        self.tap(240, 510)
        self.assertIsNone(self.g.job)
        self.expects("VRM busy")
        self.g.advance(90)
        self.power()
        self.tap(240, 510)
        self.request(SITES)
        self.respond(status=429, headers={"retry-after": "300"})
        self.g.advance(120)
        self.assertIsNone(self.g.job)
        self.start(epoch=EPOCH+449)
        self.assertIsNone(self.g.job)
        self.g.advance(1)
        self.power()

    def test_no_redirect_or_leaked_error_body(self):
        self.tap(200, 520)
        self.respond(TOKEN, status=302, headers={"location": "https://example.invalid"})
        self.expects("VRM unavailable")
        self.assertFalse(self.files)
        self.assertIsNone(self.g.job)

    def test_corrupt_or_foreign_cache(self):
        self.paired()
        data = json.loads(self.files[CACHE])
        self.files[CACHE] = "{"
        self.start()
        self.assertNotIn("TODAY", self.labels)
        self.request(SITES, extended=1, idSite=35)
        data["binding"] = "wrong"
        self.files[CACHE] = json.dumps(data)
        self.start()
        self.assertNotIn("TODAY", self.labels)
        self.files[AUTH] = "null"
        self.start()
        self.assertIsNone(self.g.job)
        self.expects("Reconnect Victron")

    def test_write_failure_and_disconnect_with_pending_request(self):
        self.tap(200, 520)
        self.vm.execute('oldwrite=ctx.storage.write; ctx.storage.write=function() return nil,"io_error" end')
        self.account()
        self.expects("Check reader storage")
        self.assertNotIn(AUTH, self.files)
        self.vm.execute("ctx.storage.write=oldwrite")
        self.tap(120, 152)
        self.power()
        self.daily()
        self.g.advance(60)
        callback = self.g.job.cb
        self.tap(350, 744)
        self.tap(130, 594)
        self.expects("Disconnect from Victron?")
        self.tap(360, 694)
        self.assertIsNone(self.g.job)
        callback(self.g.ctx, self.vm.table_from({"ok": False, "err": "timeout"}))
        self.assertFalse(self.files)
        self.start()
        self.expects("Enter VRM token")
        self.assertIsNone(self.g.job)

    def test_only_reader_contains_direct_runtime(self):
        for path in self.base.rglob("*.lua"):
            source = path.read_text()
            for forbidden in (TOKEN, "/v1/pairings", "Service HTTPS origin", "ctx.log:", "Bearer "):
                self.assertNotIn(forbidden, source, path)
        self.assertEqual(json.loads((self.base / "manifest.json").read_text())["permissions"], ["net"])


if __name__ == "__main__":
    unittest.main()

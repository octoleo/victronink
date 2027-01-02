"""Exercise Wi-Fi changes with a signed-in reader and synthetic MCP responses."""
from datetime import datetime, timezone
import json
import unittest

from oauth_flow import HOME, LOGIN, VIC, OAuthBase


class WifiRecoveryTests(OAuthBase):
    def setUp(self):
        super().setUp()
        self.paired()
        self.now = self.g.ctx.clock.now().epoch_sec
        self.login = self.files[LOGIN]

    def cold_request(self):
        self.assertEqual(self.g.keep_wifi, -1)
        req = self.req(VIC + "/mcp")
        self.assertEqual(json.loads(req.body)["method"], "initialize")
        self.assertGreaterEqual(req.timeout_ms, 30_000)

    def recovered(self):
        self.rpc("initialize")
        now = datetime.fromtimestamp(self.g.ctx.clock.now().epoch_sec, timezone.utc)
        self.readings(data_time={"time_utc": now.strftime("%Y-%m-%dT%H:%M:%SZ")})
        self.expects("Totals · ")
        self.assertEqual(self.files[LOGIN], self.login)
        for error in ("Request timed out", "Reader offline", "Saved data"):
            self.assertNotIn(error, " ".join(self.labels))

    def test_fresh_cache_starts_wifi_when_disconnected(self):
        self.start(epoch=self.now + 10, wifi=False)
        self.expects(HOME["name"], "42.6 kWh", "Connecting...")
        self.cold_request()

    def test_fresh_cache_online_waits_for_minute(self):
        self.start(epoch=self.now + 10)
        self.assertEqual(self.g.keep_wifi, -1)
        self.assertIsNone(self.g.job)
        self.g.advance(49)
        self.assertIsNone(self.g.job)
        self.g.advance(1)
        self.recovered()

    def test_radio_turns_off_while_viewing_dashboard(self):
        self.g.wifi = False
        self.g.advance(5)
        self.cold_request()
        self.respond("", 0, ok=False, err="no_network")
        self.g.advance(59)
        self.assertIsNone(self.g.job)
        self.g.advance(1)
        self.cold_request()
        self.g.wifi = True
        self.recovered()

    def test_reopen_retries_cached_timeout_while_online(self):
        self.g.advance(60)
        self.respond("", 0, ok=False, err="timeout")
        self.respond("", 0, ok=False, err="timeout")
        self.start(epoch=self.now + 65)
        self.expects("Retrying connection", "42.6 kWh")
        self.assertNotIn("Request timed out", " ".join(self.labels))
        self.recovered()

    def test_unlock_retries_totals_skipped_by_sleep_budget(self):
        self.start(lock=True, epoch=self.now + 60)
        self.g.advance(11)
        self.rpc("initialize")
        self.g.advance(8)
        self.rpc("get_live_status", {
            "id_site": HOME["id_site"], "pv_power_w": 8800,
            "data_time": {"time_utc": "2024-02-29T12:36:00Z"},
        })
        self.assertIsNone(self.g.job)
        self.expects("8.80", "42.6 kWh", "Saved data · ")
        self.assertNotIn("Request timed out", " ".join(self.labels))
        self.start(epoch=self.now + 80)
        self.recovered()

    def test_reconnect_after_offline_failure_retries_early(self):
        self.start(epoch=self.now + 10, wifi=False)
        self.cold_request()
        self.respond("", 0, ok=False, err="no_network")
        self.expects("42.6 kWh", "Reader offline")
        self.g.advance(5)
        self.assertIsNone(self.g.job)
        self.g.wifi = True
        self.g.advance(5)
        self.recovered()
        self.expects("Wi-Fi connected")
        self.g.advance(5)
        self.draw()
        self.assertNotIn("Wi-Fi connected", self.labels)

    def test_reconnect_preserves_successful_request_in_flight(self):
        self.start(epoch=self.now + 10, wifi=False)
        self.cold_request()
        self.g.first_request = self.g.job
        self.g.wifi = True
        self.g.advance(5)
        self.assertTrue(self.vm.eval("first_request == job"))
        self.recovered()
        self.g.advance(54)
        self.assertIsNone(self.g.job)

    def test_reconnect_while_request_fails_retries_after_callback(self):
        self.start(epoch=self.now + 10, wifi=False)
        self.cold_request()
        self.g.wifi = True
        self.g.advance(5)
        self.respond("", 0, ok=False, err="timeout")
        self.g.advance(5)
        self.recovered()

    def test_cold_start_and_reconnect_respect_retry_after(self):
        self.g.advance(60)
        self.respond({}, 429, {"retry-after": "120"})
        self.start(epoch=self.now + 70, wifi=False)
        self.assertIsNone(self.g.job)
        self.g.on_resume(self.g.ctx)
        self.g.advance(5)
        self.g.wifi = True
        self.g.advance(104)
        self.assertIsNone(self.g.job)
        self.g.advance(1)
        self.recovered()

    def test_resume_with_cold_radio_reconnects_immediately(self):
        self.g.wifi = False
        self.g.on_resume(self.g.ctx)
        self.cold_request()
        self.g.wifi = True
        self.recovered()
        # A fast response can arrive before the next Wi-Fi status check.
        self.g.advance(5)
        self.assertIsNone(self.g.job)

    def test_leave_cancels_reconnect_timer_and_request(self):
        self.start(epoch=self.now + 10, wifi=False)
        self.cold_request()
        self.vm.execute("paints=0; ctx.invalidate=function() paints=paints+1 end")
        self.g.on_leave(self.g.ctx)
        self.assertIsNone(self.g.job)
        self.g.wifi = True
        self.g.advance(120)
        self.assertIsNone(self.g.job)
        self.assertEqual(self.g.paints, 0)

    def test_sleep_wake_does_not_hold_wifi_open(self):
        self.start(epoch=self.now + 60, lock=True, wifi=False)
        self.assertLess(self.req(VIC + "/mcp").timeout_ms, 30_000)
        self.rpc("initialize")
        self.readings()
        self.assertIsNone(self.g.keep_wifi)

    def test_live_timeout_keeps_new_totals_and_restarts_session(self):
        self.g.advance(60)
        self.respond("", 0, ok=False, err="timeout")
        self.rpc("get_energy_stats", {
            "id_site": HOME["id_site"], "kind": "energy", "interval": "days", "timezone": "UTC",
            "start": {"time_utc": "2024-02-29T00:00:00Z"},
            "end": {"time_utc": "2024-02-29T12:36:00Z"},
            "summary_kwh": {"solar_production": 45.6},
        })
        updated = datetime.fromtimestamp(self.now + 60, timezone.utc)
        self.expects("8.40", "45.6 kWh", updated.strftime("Totals · %H:%M"))
        self.g.advance(60)
        self.recovered()

    def test_totals_timeout_keeps_live_data_and_recovers_on_reconnect(self):
        self.g.advance(60)
        self.rpc("get_live_status", {
            "id_site": HOME["id_site"], "pv_power_w": 8800,
            "data_time": {"time_utc": "2024-02-29T12:36:00Z"},
        })
        self.g.wifi = False
        self.g.advance(5)
        self.respond("", 0, ok=False, err="timeout")
        saved = datetime.fromtimestamp(self.now, timezone.utc)
        self.expects("8.80", "42.6 kWh", saved.strftime("Saved data · %H:%M"))
        self.g.wifi = True
        self.g.advance(5)
        self.recovered()


if __name__ == "__main__":
    unittest.main()

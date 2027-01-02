"""Exercise Wi-Fi changes with a signed-in reader and synthetic MCP responses."""
from datetime import datetime, timezone
import json
import unittest

from oauth_flow import HOME, LOGIN, VIC, OAuthBase


class WifiRecoveryTests(OAuthBase):
    def setUp(self):
        super().setUp()
        self.approval()
        self.sites()
        self.readings(system_state="ESS")
        self.now = self.g.ctx.clock.now().epoch_sec
        self.login = self.files[LOGIN]

    def dashboard(self, *values, totals_at=None, state="ESS", countdown="01:00"):
        timestamp = datetime.fromtimestamp(totals_at or self.now, timezone.utc)
        self.expects(HOME["name"], timestamp.strftime("Totals · %H:%M"), *values)
        self.assertIn(state, self.labels)
        if self.g.lock:
            self.assertNotIn("Details", self.labels)
            self.assertNotIn("Settings", self.labels)
            self.assertNotIn("01:00", self.labels)
        else:
            self.assertIn(countdown, self.labels)
        for message in ("Request timed out", "Reader offline", "Saved data", "Delayed data",
                        "Connecting...", "Retrying connection", "Wi-Fi connected", "Network unavailable",
                        "Cannot reach VRM", "VRM busy", "VRM unavailable"):
            self.assertNotIn(message, " ".join(self.labels))

    def cold_request(self):
        self.assertEqual(self.g.keep_wifi, -1)
        req = self.req(VIC + "/mcp")
        self.assertEqual(json.loads(req.body)["method"], "initialize")
        self.assertGreaterEqual(req.timeout_ms, 30_000)

    def updated_live(self):
        self.rpc("get_live_status", {
            "id_site": HOME["id_site"], "pv_power_w": 8800, "system_state": "Inverting",
            "data_time": {"time_utc": "2024-02-29T12:36:00Z"},
        })

    def updated_totals(self):
        self.rpc("get_energy_stats", {
            "id_site": HOME["id_site"], "kind": "energy", "interval": "days", "timezone": "UTC",
            "start": {"time_utc": "2024-02-29T00:00:00Z"},
            "end": {"time_utc": "2024-02-29T12:36:00Z"},
            "summary_kwh": {"solar_production": 45.6},
        })

    def recovered(self, countdown="01:00"):
        self.rpc("initialize")
        now = datetime.fromtimestamp(self.g.ctx.clock.now().epoch_sec, timezone.utc)
        self.readings(system_state="ESS", data_time={"time_utc": now.strftime("%Y-%m-%dT%H:%M:%SZ")})
        self.dashboard("42.6 kWh", totals_at=self.g.ctx.clock.now().epoch_sec, countdown=countdown)
        self.assertEqual(self.files[LOGIN], self.login)
        self.tap(355, 742)
        self.expects("Settings")
        for error in ("Request timed out", "Reader offline", "Saved data", "VRM busy"):
            self.assertNotIn(error, " ".join(self.labels))
        self.key("back")

    def test_fresh_cache_starts_wifi_when_disconnected(self):
        self.start(epoch=self.now + 10, wifi=False)
        self.dashboard("42.6 kWh")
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
        self.dashboard("8.40", "42.6 kWh")
        self.error_in_settings("Request timed out")
        self.start(lock=True, net=False, epoch=self.now + 64)
        self.dashboard("8.40", "42.6 kWh", "As of 12:34")
        self.start(epoch=self.now + 65)
        self.dashboard("8.40", "42.6 kWh")
        self.recovered()

    def test_stale_readings_keep_last_reported_state_on_wake(self):
        self.start(lock=True, net=False, epoch=self.now + 300)
        self.dashboard("8.40", "42.6 kWh", "As of 12:34")
        self.start(epoch=self.now + 301, wifi=False)
        self.dashboard("8.40", "42.6 kWh")
        self.respond("", 0, ok=False, err="no_network")
        self.dashboard("8.40", "42.6 kWh")
        self.error_in_settings("Reader offline")

    def test_unlock_retries_totals_skipped_by_sleep_budget(self):
        self.start(lock=True, epoch=self.now + 60)
        self.g.advance(11)
        self.rpc("initialize")
        self.g.advance(15)
        self.updated_live()
        self.assertIsNone(self.g.job)
        self.dashboard("8.80", "42.6 kWh", "As of 12:36", state="Inverting")
        self.start(epoch=self.now + 87)
        self.dashboard("8.80", "42.6 kWh", state="Inverting")
        self.recovered()

    def test_slow_wake_uses_remaining_budget_for_today(self):
        self.start(lock=True, epoch=self.now + 60)
        self.g.advance(11)
        self.rpc("initialize")
        self.g.advance(8)
        self.updated_live()
        self.assertEqual(self.req(VIC + "/mcp").timeout_ms, 7000)
        self.updated_totals()
        self.dashboard("8.80", "45.6 kWh", "As of 12:36", totals_at=self.now + 79, state="Inverting")

    def test_reconnect_after_offline_failure_retries_early(self):
        self.start(epoch=self.now + 10, wifi=False)
        self.cold_request()
        self.respond("", 0, ok=False, err="no_network")
        self.dashboard("42.6 kWh")
        self.error_in_settings("Reader offline")
        self.g.advance(5)
        self.assertIsNone(self.g.job)
        self.g.wifi = True
        self.g.advance(5)
        self.recovered()
        self.g.advance(5)
        self.draw()
        self.dashboard("42.6 kWh", totals_at=self.now + 20, countdown="00:55")

    def test_reconnect_preserves_successful_request_in_flight(self):
        self.start(epoch=self.now + 10, wifi=False)
        self.cold_request()
        self.g.first_request = self.g.job
        self.g.wifi = True
        self.g.advance(5)
        self.assertTrue(self.vm.eval("first_request == job"))
        self.recovered(countdown="00:55")
        self.g.advance(54)
        self.assertIsNone(self.g.job)

    def test_reconnect_while_request_fails_retries_after_callback(self):
        self.start(epoch=self.now + 10, wifi=False)
        self.cold_request()
        self.g.wifi = True
        self.g.advance(5)
        self.respond("", 0, ok=False, err="timeout")
        self.g.advance(1)
        self.recovered()

    def test_cold_start_and_reconnect_respect_retry_after(self):
        self.g.advance(60)
        self.respond({}, 429, {"retry-after": "120"})
        self.start(epoch=self.now + 70, wifi=False)
        self.assertIsNone(self.g.job)
        self.dashboard("42.6 kWh", countdown="01:50")
        self.error_in_settings("VRM busy")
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

    def test_first_live_timeout_still_shows_valid_totals(self):
        self.files.clear()
        self.start()
        self.approval()
        self.sites()
        self.respond("", 0, ok=False, err="timeout")
        self.updated_totals()
        for locked in (False, True):
            if locked:
                self.start(lock=True, net=False, epoch=self.now + 10)
            self.expects(HOME["name"], "TODAY", "45.6 kWh", "Totals · 12:35")
            for text in ("ESS", "Request timed out", "Saved data", "0.00 kW", "BATTERY", "GRID"):
                self.assertNotIn(text, " ".join(self.labels))
        self.start(epoch=self.now + 15)
        self.login = self.files[LOGIN]
        self.recovered()

    def test_live_timeout_keeps_new_totals_and_restarts_session(self):
        self.g.advance(60)
        self.respond("", 0, ok=False, err="timeout")
        self.updated_totals()
        self.dashboard("8.40", "45.6 kWh", totals_at=self.now + 60)
        self.error_in_settings("Latest report · Request timed out")
        self.g.advance(60)
        self.recovered()

    def test_sleep_live_timeout_preserves_updated_totals_after_unlock(self):
        self.start(lock=True, epoch=self.now + 60)
        self.rpc("initialize")
        self.respond("", 0, ok=False, err="timeout")
        self.updated_totals()
        self.dashboard("8.40", "45.6 kWh", "As of 12:34", totals_at=self.now + 60)
        self.start(epoch=self.now + 65)
        self.dashboard("8.40", "45.6 kWh", totals_at=self.now + 60)
        self.recovered()

    def test_totals_timeout_keeps_live_data_and_recovers_on_reconnect(self):
        self.g.advance(60)
        self.updated_live()
        self.g.wifi = False
        self.g.advance(5)
        self.respond("", 0, ok=False, err="timeout")
        self.dashboard("8.80", "42.6 kWh", state="Inverting", countdown="00:55")
        self.error_in_settings("Totals · Request timed out")
        self.g.wifi = True
        self.g.advance(5)
        self.recovered()


if __name__ == "__main__":
    unittest.main()

"""Run with python -m unittest test_energy from the service directory."""
import json
from datetime import UTC, datetime, timedelta
from unittest import TestCase

from energy import demo_data, render_cached, snapshot


class TestEnergy(TestCase):
    def setUp(self):
        self.now = datetime(2026, 5, 5, 14, 32, 45, tzinfo=UTC)
        self.live, self.daily = demo_data(12, self.now)

    def read(self, **kwargs):
        params = dict(id_site=12, site_name="Home installation", binding_revision="12.1",
                      now=self.now, daily=self.daily)
        params.update(kwargs)
        return snapshot(self.live, **params)

    def test_demo_reproduces_reference(self):
        result = self.read(demo=True)
        self.assertEqual(result["source"]["kind"], "demo")
        self.assertEqual(result["schema_version"], 1)
        self.assertEqual(result["refresh_after_seconds"], 60)
        self.assertIs(result["states"]["has_alarm"], False)
        self.assertEqual(result["metrics"]["pv_dc_w"]["value"], 5200)
        self.assertEqual(result["metrics"]["grid_power_w"]["value"], -4800)
        self.assertEqual(result["metrics"]["battery_power_w"]["value"], 1200)
        self.assertEqual(result["today"]["to_grid_kwh"], 18.4)
        self.assertLess(len(json.dumps(result)), 16 * 1024)

    def test_live_uses_summary_and_does_not_assume_diagnostics_or_alarm_status(self):
        self.live["attributes"] = [{"value": "test-only diagnostic"}]
        self.live.update(battery_power_w=-700, battery_state="Discharging",
                         grid_power_w=8000, dc_system_w=900, system_state="Unknown state")
        result = self.read()
        self.assertNotIn("test-only diagnostic", json.dumps(result))
        metrics = result["metrics"]
        self.assertEqual(metrics["ac_loads_w"]["value"], 2400)
        self.assertEqual(metrics["dc_system_w"]["value"], 900)
        self.assertEqual(metrics["pv_power_w"]["value"], 8400)
        self.assertEqual(metrics["battery_power_w"]["value"], -700)
        self.assertEqual(metrics["grid_power_w"]["value"], 8000)
        self.assertEqual(result["states"]["battery_state"], "Discharging")
        self.assertEqual(result["states"]["system_state"], "Unknown state")
        self.assertIsNone(result["states"]["has_alarm"])
        self.assertEqual(metrics["grid_frequency_hz"]["quality"], "unavailable")
        self.assertEqual(metrics["pv_ac_w"]["quality"], "unavailable")

    def test_preserves_zero_and_unknown(self):
        self.live.update(grid_power_w=None, battery_soc_percent=0, pv_power_w=0)
        del self.live["ac_loads_w"]
        result = self.read()
        metrics = result["metrics"]
        self.assertIsNone(result["site"]["capabilities"]["grid"])
        self.assertEqual(metrics["pv_power_w"], {"value": 0, "unit": "W", "quality": "available"})
        self.assertEqual(metrics["battery_soc_percent"]["value"], 0)
        self.assertEqual(metrics["grid_power_w"], {"value": None, "unit": "W", "quality": "unavailable"})
        self.assertIsNone(metrics["ac_loads_w"]["value"])

    def test_out_of_range_soc_is_not_clamped(self):
        self.live["battery_soc_percent"] = 100.1
        soc = self.read()["metrics"]["battery_soc_percent"]
        self.assertEqual(soc["quality"], "invalid")
        self.assertIsNone(soc["value"])

    def test_does_not_mix_installations(self):
        for other in (1, "12", 12.0, True, None):
            with self.subTest(other=other):
                with self.assertRaises(ValueError):
                    self.read(id_site=other)
        self.daily["id_site"] = 2
        self.assertIsNone(self.read()["today"]["solar_kwh"])

    def test_rejects_invalid_live_numbers(self):
        for bad in ("0", False, float("inf"), float("nan"), -float("inf"), 10**400):
            with self.subTest(value=bad):
                self.live["pv_power_w"] = bad
                with self.assertRaises(ValueError):
                    self.read()

    def test_unknown_timestamp_and_no_fictitious_checkin(self):
        self.live.update(data_time=None, data_age_minutes=2)
        source = self.read()["source"]
        self.assertEqual(source["connection_state"], "unknown")
        for field in ("measurement_at", "confirmed_at", "logged_at", "latest_value_at", "age_seconds"):
            self.assertIsNone(source[field])
        self.live["data_time"] = {"time_utc": "2026-05-05T14:33:00Z"}
        self.assertIsNone(self.read()["source"]["age_seconds"])
        for bad in ("2026-05-05 14:32:00", "invalid", None):
            self.live["data_time"] = {"time_utc": bad}
            with self.assertRaises(ValueError):
                self.read()
        del self.live["data_time"]
        with self.assertRaises(ValueError):
            self.read()

    def test_cache_keeps_original_source_age_and_service_contact(self):
        first = self.read(received_at=self.now - timedelta(seconds=10))
        later = render_cached(first, now=self.now + timedelta(minutes=3), refresh_after_seconds=120)
        self.assertEqual(first["source"]["age_seconds"], 45)
        self.assertEqual(later["source"]["age_seconds"], 225)
        self.assertEqual(first["data_revision"], later["data_revision"])
        self.assertEqual(first["source"]["received_at"], later["source"]["received_at"])
        self.assertEqual(later["refresh_after_seconds"], 120)
        self.assertNotEqual(first["generated_at"], later["generated_at"])
        self.live["data_time"]["time_utc"] = "2026-05-05T14:32:01Z"
        self.assertNotEqual(first["data_revision"], self.read()["data_revision"])

    def test_daily_summary_ignores_individual_flows(self):
        self.daily["totals"] = [{"code": "Pb", "kwh": 1000}]
        self.daily["summary_kwh"].update(grid_import=0)
        del self.daily["summary_kwh"]["grid_export"]
        day = self.read(daily_received_at=self.now - timedelta(minutes=2))["today"]
        self.assertEqual(day["from_grid_kwh"], 0)
        self.assertIsNone(day["to_grid_kwh"])
        self.assertEqual(day["solar_kwh"], 42.6)
        self.assertEqual(day["consumed_kwh"], 17.8)
        self.assertEqual(day["updated_at"], "2026-05-05T14:30:45Z")

    def test_daily_failures_do_not_hide_power(self):
        for override in ({"kind": "solar"}, {"interval": "hours"}, {"summary_kwh": {}},
                         {"summary_kwh": {"consumption": float("nan")}}, {"timezone": "Bad/zone"},
                         {"start": None}, {"end": {}}, {"start": {"time_utc": "2026-05-04T00:00:00Z"}},
                         {"end": {"time_utc": "2026-05-06T04:00:00Z"}}):
            with self.subTest(values=override):
                result = self.read(daily=dict(self.daily, **override))
                self.assertTrue(all(v is None for v in result["today"].values()))
                self.assertEqual(result["metrics"]["pv_power_w"]["value"], 8400)
        self.assertIsNone(self.read(daily=None)["today"]["date"])

    def test_local_date_rollover_clears_yesterday_in_cached_and_new_readings(self):
        self.daily["timezone"] = "Africa/Windhoek"
        self.daily["start"]["time_utc"] = "2026-05-04T22:00:00Z"
        first = self.read()
        self.assertEqual(first["today"]["date"], "2026-05-05")
        self.assertEqual(first["today"]["expires_at"], "2026-05-05T22:00:00Z")
        midnight = self.now.replace(hour=22, minute=0, second=0)
        self.assertEqual(first["today"]["expires_epoch"], int(midnight.timestamp()))
        for later in (render_cached(first, now=midnight), self.read(now=midnight)):
            self.assertIsNone(later["today"]["date"])
            self.assertIsNone(later["today"]["consumed_kwh"])
            self.assertNotEqual(first["data_revision"], later["data_revision"])

    def test_local_dst_day_has_23_hours(self):
        now = datetime(2026, 3, 29, 20, 0, tzinfo=UTC)
        self.daily.update(timezone="Europe/Berlin", start={"time_utc": "2026-03-28T23:00:00Z"},
                          end={"time_utc": "2026-03-29T18:00:00Z"})
        result = self.read(now=now)
        self.assertEqual(result["today"]["expires_at"], "2026-03-29T22:00:00Z")

"""Reduce Victron MCP structuredContent to the version 1 display contract.

No upstream credentials or raw diagnostic records are returned. The newest
reported timestamp does not imply a measurement time for individual channels.
"""
from __future__ import annotations

import hashlib
import json
import math
from copy import deepcopy
from datetime import UTC, datetime, time, timedelta
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

UNITS = {
    "pv_power_w": "W",
    "battery_soc_percent": "%",
    "battery_voltage_v": "V",
    "battery_current_a": "A",
    "battery_power_w": "W",
    "grid_power_w": "W",
    "ac_loads_w": "W",
    "generator_power_w": "W",
    "dc_system_w": "W",
}
# These extra channels illustrate the visual reference only. They are absent
# from the verified get_live_status summary, even on some fully equipped sites.
DEMO_UNITS = {
    "pv_dc_w": "W", "pv_ac_w": "W",
    "grid_voltage_v": "V", "grid_current_a": "A", "grid_frequency_hz": "Hz",
    "ac_input_w": "W", "ac_output_w": "W",
}
STATES = ("battery_state", "system_state", "inverter_charger_state")
# get_energy_stats(kind="energy", period="today", interval="days").summary_kwh
DAILY = {
    "solar_kwh": "solar_production",
    "consumed_kwh": "consumption",
    "from_grid_kwh": "grid_import",
    "to_grid_kwh": "grid_export",
}


def _clock(value: datetime | None) -> datetime:
    if value is None:
        return datetime.now(UTC)
    if not isinstance(value, datetime) or value.utcoffset() is None:
        raise ValueError("Expected a timezone-aware datetime")
    return value.astimezone(UTC)


def _iso(value: datetime) -> str:
    return value.astimezone(UTC).isoformat(timespec="seconds").replace("+00:00", "Z")


def _timestamp(value: str) -> datetime:
    if not isinstance(value, str) or len(value) > 48:
        raise ValueError("Expected an ISO timestamp")
    parsed = datetime.fromisoformat(value)
    if parsed.utcoffset() != timedelta(0):
        raise ValueError("Expected a UTC timestamp")
    return parsed


def _zone(name: str | None) -> ZoneInfo | None:
    if not isinstance(name, str) or not name or len(name) > 64:
        return None
    try:
        return ZoneInfo(name)
    except (ZoneInfoNotFoundError, ValueError, OSError):
        return None


def _text(value: str | None, limit: int = 64) -> str | None:
    if value is None:
        return None
    if not isinstance(value, str):
        raise ValueError("Expected a text field")
    return "".join(c for c in value[:limit] if c.isprintable()).strip() or None


def _number(value: object) -> int | float | None:
    if value is None:
        return None
    if type(value) not in (int, float) or abs(value) > 2**53 or not math.isfinite(value):
        raise ValueError("Expected a finite numeric field")
    return value


def _metric(value: object, unit: str) -> dict:
    value = _number(value)
    quality = "unavailable" if value is None else "available"
    if unit == "%" and value is not None and not 0 <= value <= 100:
        quality, value = "invalid", None
    return {"value": value, "unit": unit, "quality": quality}


def _empty_day() -> dict:
    return dict.fromkeys((*DAILY, "date", "updated_at", "expires_at", "expires_epoch"))


def _today(stats: dict | None, site_id: int, zone: ZoneInfo | None,
           received: datetime, now: datetime) -> dict:
    """Use installation-local dates, never integrate sampled watts into kWh.

    updated_at denotes successful service retrieval, not the last meter sample.
    expires_at lets offline readers invalidate the row at local midnight.
    A malformed stats response must not hide otherwise valid power readings.
    """
    if not isinstance(stats, dict) or type(stats.get("id_site")) is not int:
        return _empty_day()
    if stats["id_site"] != site_id or stats.get("kind") != "energy" or stats.get("interval") != "days":
        return _empty_day()
    if not isinstance(stats.get("summary_kwh"), dict):
        return _empty_day()
    zone = _zone(stats.get("timezone")) if stats.get("timezone") else zone
    if zone is None:
        return _empty_day()
    try:
        today = now.astimezone(zone).date()
        start = _timestamp(stats["start"]["time_utc"]).astimezone(zone)
        end = _timestamp(stats["end"]["time_utc"])
        midnight = datetime.combine(today, time.min, tzinfo=zone)
        tomorrow = datetime.combine(today + timedelta(days=1), time.min, tzinfo=zone)
        if (start != midnight or end < midnight or end > tomorrow or
                received.astimezone(zone).date() != today):
            return _empty_day()
        result = {key: _number(stats["summary_kwh"].get(name)) for key, name in DAILY.items()}
        if all(value is None for value in result.values()):
            return _empty_day()
        return dict(result, date=today.isoformat(), updated_at=_iso(received),
                    expires_at=_iso(tomorrow), expires_epoch=int(tomorrow.timestamp()))
    except (KeyError, ValueError, TypeError, OverflowError):
        return _empty_day()


def _revision(data: object) -> str:
    encoded = json.dumps(data, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return hashlib.sha256(encoded.encode()).hexdigest()[:24]


def _stamp(result: dict, now: datetime, refresh_after_seconds: int) -> dict:
    source = result["source"]
    latest = source["latest_value_at"]
    age = (now - _timestamp(latest)).total_seconds() if latest else None
    source["age_seconds"] = min(int(age), 2**31 - 1) if age is not None and age >= 0 else None
    expires = result["today"]["expires_at"]
    if expires and now >= _timestamp(expires):
        result["today"] = _empty_day()
    # A new HTTP response or age alone is not a new set of readings.
    result["data_revision"] = _revision([
        result["site"]["id"], latest, result["metrics"], result["states"],
        result["today"]["date"], *[result["today"][k] for k in DAILY],
    ])
    result["generated_at"] = _iso(now)
    result["refresh_after_seconds"] = max(1, int(refresh_after_seconds))
    if len(json.dumps(result, allow_nan=False).encode()) > 16 * 1024:
        raise ValueError("Display snapshot exceeds its size limit")
    return result


def snapshot(live: dict, *, id_site: int, site_name: str, binding_revision: str,
             daily: dict | None = None, daily_received_at: datetime | None = None,
             received_at: datetime | None = None, now: datetime | None = None,
             demo: bool = False, refresh_after_seconds: int = 60, site_ref: str | None = None) -> dict:
    """Map only explicitly verified provider fields for the authorized site."""
    if (type(id_site) is not int or id_site <= 0 or not isinstance(live, dict)
            or type(live.get("id_site")) is not int or live["id_site"] != id_site):
        raise ValueError("Invalid installation identity")
    if "data_time" not in live:
        raise ValueError("Missing upstream data_time field")
    stamp = live["data_time"]
    if stamp is not None and not isinstance(stamp, dict):
        raise ValueError("Invalid upstream time")
    latest = None if stamp is None else _timestamp(stamp.get("time_utc"))
    current = _clock(now)
    received = _clock(received_at or current)
    zone = _zone(live.get("timezone"))
    name = _text(site_name, 120) or "Installation"
    binding = str(binding_revision)
    if binding_revision is None or not binding.strip() or len(binding) > 128:
        raise ValueError("Missing or invalid binding revision")
    metrics = {key: _metric(live.get(key), unit) for key, unit in UNITS.items()}
    for key, unit in DEMO_UNITS.items():
        metrics[key] = _metric(live.get(key) if demo else None, unit)
    states = {key: _text(live.get(key)) for key in STATES}
    states["has_alarm"] = live.get("has_alarm") if demo and type(live.get("has_alarm")) is bool else None
    result = {
        "schema_version": 1,
        "binding_revision": binding,
        "site": {
            "id": site_ref or _revision([id_site, binding]),
            "name": name, "display_alias": name, "timezone": zone.key if zone else None,
            "capabilities": {
                label: True if metrics[field]["value"] is not None else None
                for label, field in (("solar", "pv_power_w"), ("battery", "battery_soc_percent"),
                                     ("grid", "grid_power_w"), ("consumption", "ac_loads_w"))
            },
        },
        "source": {
            "kind": "demo" if demo else "victron_mcp",
            "received_at": _iso(received), "latest_value_at": _iso(latest) if latest else None,
            "measurement_at": None, "logged_at": None, "confirmed_at": None,
            "freshness_basis": "newest_reported_value", "connection_state": "unknown",
        },
        "metrics": metrics,
        "states": states,
        "today": _today(daily, id_site, zone, _clock(daily_received_at or received), current),
    }
    return _stamp(result, current, refresh_after_seconds)


def render_cached(cached_snapshot: dict, *, now: datetime | None = None,
                  refresh_after_seconds: int = 60) -> dict:
    """Return an independently aged response without changing shared cache state."""
    return _stamp(deepcopy(cached_snapshot), _clock(now), refresh_after_seconds)


def demo_data(id_site: int, now: datetime | None = None) -> tuple[dict, dict]:
    """Reproduce the supplied illustration with explicitly synthetic readings."""
    current = _clock(now).replace(second=0, microsecond=0)
    start = current.replace(hour=0, minute=0)
    live = {
        "id_site": id_site, "data_time": {"time_utc": _iso(current)}, "timezone": "UTC",
        "pv_power_w": 8400, "pv_dc_w": 5200, "pv_ac_w": 3200,
        "battery_power_w": 1200, "battery_voltage_v": 53.2,
        "battery_current_a": 22.6, "battery_soc_percent": 86, "battery_state": "Charging",
        "grid_power_w": -4800, "grid_voltage_v": 230, "grid_current_a": 20.9,
        "grid_frequency_hz": 50, "ac_loads_w": 2400, "ac_input_w": 0, "ac_output_w": 2400,
        "system_state": "ESS", "has_alarm": False,
    }
    daily = {
        "id_site": id_site, "kind": "energy", "interval": "days", "timezone": "UTC",
        "start": {"time_utc": _iso(start)}, "end": {"time_utc": _iso(current)},
        "summary_kwh": {"solar_production": 42.6, "consumption": 17.8,
                        "grid_import": 1.2, "grid_export": 18.4},
    }
    return live, daily

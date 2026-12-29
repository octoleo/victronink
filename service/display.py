"""Single-process, request-driven display cache. Never stores access tokens."""
from __future__ import annotations

import asyncio
import math
import time
from dataclasses import dataclass, field
from datetime import UTC, datetime

from energy import render_cached, snapshot
from provider import ProviderError


@dataclass
class _Entry:
    lock: asyncio.Lock = field(default_factory=asyncio.Lock)
    data: dict | None = None
    next_live: float = 0
    next_daily: float = 0
    failure: int = 503
    touched: float = 0
    invalidated: bool = False


class Display:
    """Each binding revision identifies one authorized grant. Never key by site alone."""
    def __init__(self, *, limit=512, clock=time.monotonic):
        self._entries = {}
        self._limit = limit
        self._clock = clock

    def invalidate(self, binding_revision):
        for key in list(self._entries):
            if key[0] == str(binding_revision):
                entry = self._entries.pop(key)
                entry.data = None
                entry.invalidated = True  # Also guard callers already awaiting a fetch.

    def _entry(self, key):
        now = self._clock()
        for identity, entry in list(self._entries.items()):
            if not entry.lock.locked() and now >= max(entry.next_live, entry.touched + 1800):
                del self._entries[identity]
        if key not in self._entries:
            if len(self._entries) >= self._limit:
                # Do not evict in-flight work or remove an outstanding Retry-After.
                eligible = [k for k, e in self._entries.items() if not e.lock.locked() and e.next_live <= now]
                if not eligible:
                    raise ProviderError()
                del self._entries[min(eligible, key=lambda k: self._entries[k].touched)]
            self._entries[key] = _Entry()
        self._entries[key].touched = now
        return self._entries[key]

    async def fetch(self, provider, grant, *, id_site, site_name, binding_revision):
        entry = self._entry((str(binding_revision), id_site))
        async with entry.lock:
            if entry.invalidated:
                raise ProviderError(403)
            now = self._clock()
            if now >= entry.next_live:
                previous = entry.data
                entry.data = None
                # Reserve a slot even if the HTTP client disconnects mid-fetch.
                entry.next_live, entry.failure = now + 60, 503
                try:
                    data = await self._read(entry, previous, provider, grant, id_site,
                                            site_name, binding_revision)
                except ProviderError as exc:
                    entry.failure = exc.status
                    entry.next_live = max(entry.next_live, self._clock() + exc.retry)
                except (ValueError, TypeError, TimeoutError, OverflowError):
                    # Treat a malformed upstream document as a transient failure.
                    entry.next_live = self._clock() + 60
                else:
                    if not entry.invalidated:
                        entry.data = data
            if entry.invalidated:
                raise ProviderError(403)
            wait = max(1, math.ceil(entry.next_live - self._clock()))
            if entry.data is None:
                raise ProviderError(entry.failure, wait)
            return render_cached(entry.data, refresh_after_seconds=wait)

    async def _read(self, entry, previous, provider, grant, id_site, site_name, revision):
        live = daily = received = daily_at = None
        day = previous["today"] if previous else {}
        expiry = day.get("expires_epoch")
        due = self._clock() >= entry.next_daily or (expiry and time.time() >= expiry)
        try:
            async with asyncio.timeout(17), provider.tools(grant) as call:
                live = await call("get_live_status", {"id_site": id_site})
                received = datetime.now(UTC)
                if due and not entry.invalidated:
                    entry.next_daily = self._clock() + 900
                    async with asyncio.timeout(6):
                        daily = await call("get_energy_stats", {
                            "id_site": id_site, "kind": "energy", "period": "today", "interval": "days"
                        })
                        daily_at = datetime.now(UTC)
        except (ProviderError, TimeoutError) as exc:
            if received is None or isinstance(exc, ProviderError) and exc.status in (401, 403):
                raise
            # An optional stats failure must not discard a successful status.
            if isinstance(exc, ProviderError):
                entry.next_live = max(entry.next_live, self._clock() + exc.retry)
        result = snapshot(live, id_site=id_site, site_name=site_name, binding_revision=revision,
                          daily=daily, daily_received_at=daily_at, received_at=received,
                          demo=provider.demo)
        if day and (not due or daily is None):
            # render_cached checks local rollover on every response.
            result["today"] = day
        return result

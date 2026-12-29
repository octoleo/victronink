import asyncio
from contextlib import asynccontextmanager
from unittest import IsolatedAsyncioTestCase

from display import Display
from energy import demo_data
from provider import ProviderError


class Counter:
    demo = True

    def __init__(self):
        self.calls = []
        self.fail = {}
        self.started = asyncio.Event()

    @asynccontextmanager
    async def tools(self, grant):
        async def call(name, args):
            self.calls.append((name, args))
            self.started.set()
            await asyncio.sleep(0)
            if name in self.fail:
                raise self.fail[name]
            live, daily = demo_data(args["id_site"])
            return live if name == "get_live_status" else daily
        yield call


class DisplayTests(IsolatedAsyncioTestCase):
    def setUp(self):
        self.tick = 0
        self.cache = Display(clock=lambda: self.tick)
        self.provider = Counter()

    async def read(self, revision="one", site=1):
        return await self.cache.fetch(self.provider, {}, id_site=site, site_name="Demo",
                                      binding_revision=revision)

    async def test_concurrent_calls_and_independent_daily_budget(self):
        responses = await asyncio.gather(*(self.read() for i in range(12)))
        self.assertEqual(len(self.provider.calls), 2)
        self.assertEqual(self.provider.calls[1][1], dict(id_site=1, kind="energy", period="today", interval="days"))
        self.assertIsNot(responses[0]["metrics"], responses[1]["metrics"])
        self.tick = 7
        self.assertEqual((await self.read())["refresh_after_seconds"], 53)
        self.tick = 60
        self.assertEqual((await self.read())["today"]["consumed_kwh"], 17.8)
        self.assertEqual(len(self.provider.calls), 3)
        self.tick = 900
        await self.read()
        self.assertEqual(len(self.provider.calls), 5)

    async def test_isolate_bindings_and_sites(self):
        await self.read()
        await self.read(revision="two")
        await self.read(site=2)
        self.assertEqual(len(self.provider.calls), 6)

    async def test_live_backoff(self):
        self.provider.fail["get_live_status"] = ProviderError(429, 240)
        for self.tick in (0, 30, 120):
            with self.assertRaises(ProviderError) as error:
                await self.read()
            self.assertEqual(error.exception.status, 429)
            self.assertEqual(error.exception.retry, 240 - self.tick)
        self.assertEqual(len(self.provider.calls), 1)
        self.provider.fail.clear()
        self.tick = 240
        self.assertEqual((await self.read())["today"]["solar_kwh"], 42.6)

    async def test_failed_stats_keeps_status_without_ignoring_rate_limit(self):
        self.provider.fail["get_energy_stats"] = ProviderError(429, 300)
        result = await self.read()
        self.assertEqual(result["metrics"]["pv_power_w"]["value"], 8400)
        self.assertIsNone(result["today"]["date"])
        self.assertEqual(result["refresh_after_seconds"], 300)
        self.tick = 150
        await self.read()
        self.assertEqual(len(self.provider.calls), 2)

    async def test_stats_permission_denied_does_not_expose_new_data(self):
        self.provider.fail["get_energy_stats"] = ProviderError(403)
        with self.assertRaises(ProviderError) as error:
            await self.read()
        self.assertEqual(error.exception.status, 403)

    async def test_invalidation_during_request(self):
        pending = asyncio.create_task(self.read())
        await self.provider.started.wait()
        self.cache.invalidate("one")
        with self.assertRaises(ProviderError) as error:
            await pending
        self.assertEqual(error.exception.status, 403)
        self.assertEqual(len(self.provider.calls), 1)

    async def test_bounded_cache_respects_reserved_budget(self):
        self.cache = Display(limit=1, clock=lambda: self.tick)
        await self.read()
        with self.assertRaises(ProviderError):
            await self.read(site=2)
        self.tick = 70
        await self.read(site=2)
        self.assertEqual(len(self.provider.calls), 4)

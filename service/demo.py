"""Run the local phone pairing demo with a temporary reader in this terminal."""
import asyncio
from http.client import HTTPConnection
import json
import os
import time

import uvicorn

from main import create_app


def request(method, path, credential=None):
    conn = HTTPConnection("127.0.0.1", 8000, timeout=5)
    try:
        headers = {"Authorization": "Bearer " + credential} if credential else {}
        conn.request(method, path, headers=headers)
        reply = conn.getresponse()
        if reply.status // 100 != 2:
            raise RuntimeError(f"Local demo endpoint returned HTTP {reply.status}.")
        body = reply.read()
        return json.loads(body) if body else {}
    finally:
        conn.close()


def exercise():
    data = request("POST", "/v1/pairings")
    path = "/v1/pairings/" + data["id"]
    print("\nOpen this link in a browser on this computer.", flush=True)
    print(data["phone_url"], flush=True)
    print("Confirm this code on the page", data["code"], flush=True)
    for _ in range(data["expires_in"] // data["interval"]):
        time.sleep(data["interval"])
        status = request("GET", path, data["poll_token"])["status"]
        if status == "approved":
            credential = request("POST", path + "/claim", data["poll_token"])["reader_token"]
            snapshot = request("GET", "/v1/display", credential)
            print("\nDemo data received for", snapshot["site"]["name"])
            for field in ("pv_power_w", "battery_soc_percent", "grid_power_w", "ac_loads_w"):
                m = snapshot["metrics"][field]
                print(f"{field:<22} {m['value']:>7} {m['unit']}")
            request("DELETE", "/v1/reader", credential)
            print("Temporary demo reader disconnected.")
            return
        if status != "pending":
            break
    print("No connection was made.")


async def demo():
    os.environ.update(ENERGY_MODE="demo", ENERGY_ORIGIN="http://127.0.0.1:8000")
    server = uvicorn.Server(uvicorn.Config(create_app(), host="127.0.0.1", port=8000,
                                            access_log=False, log_level="warning"))
    server_task = asyncio.create_task(server.serve())
    try:
        while not server.started:
            if server_task.done():
                return await server_task
            await asyncio.sleep(0.1)
        await asyncio.to_thread(exercise)
    finally:
        server.should_exit = True
        await server_task


if __name__ == "__main__":
    asyncio.run(demo())

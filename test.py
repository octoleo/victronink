"""Run the Victronink reader, registration and Worker tests."""
import argparse
import os
from pathlib import Path
from subprocess import run
from sys import executable

from lupa.lua55 import LuaRuntime

root = Path(__file__).resolve().parent


def check_lua(path):
    lua = LuaRuntime()
    lua.globals().arg = lua.table_from({0: path})
    lua.execute((root / path).read_text(encoding="utf-8"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reader", action="store_true", help="Test just the Lua reader without Node.js")
    args = parser.parse_args()
    os.chdir(root)
    run([executable, "tests/oauth_flow.py", "-v"], check=True)
    check_lua("tests/test_mcp.lua")
    check_lua("tests/board_test.lua")
    if args.reader:
        run([executable, "tests/test_locales.py", "-v"], check=True)
        run([executable, "tests/test_wifi.py", "-v"], check=True)
    else:
        run([executable, "tests/worker_flow.py", "-v"], check=True)
        run(["npm", "test"], cwd=root / "worker", check=True)
        run([executable, "-m", "unittest", "discover", "-s", "tests", "-v"], check=True)

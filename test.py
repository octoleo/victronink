"""Run the direct Lua reader checks, plus the optional hosted pilot by default."""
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
    parser.add_argument("--reader", action="store_true", help="Test only the direct VRM app")
    args = parser.parse_args()
    os.chdir(root)
    run([executable, "tests/direct_flow.py", "-v"], check=True)
    check_lua("tests/vrm_test.lua")
    check_lua("tests/board_test.lua")
    if not args.reader:
        run([executable, "-m", "unittest", "discover", "-v"], cwd=root / "service", check=True)
        run([executable, "tests/reader_flow.py", "-v"], check=True)
        check_lua("tests/link_test.lua")

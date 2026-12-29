"""Run the offline service, reader and cross-language checks."""
import os
from pathlib import Path
from subprocess import run
from sys import executable
from lupa.lua55 import LuaRuntime

root = Path(__file__).resolve().parent
run([executable, "-m", "unittest", "discover", "-v"], cwd=root / "service", check=True)
run([executable, "tests/reader_flow.py", "-v"], cwd=root, check=True)
os.chdir(root)
for file in ["tests/board_test.lua", "tests/link_test.lua"]:
    lua = LuaRuntime()
    lua.globals().arg = lua.table_from({0: file})
    lua.execute((root / file).read_text())

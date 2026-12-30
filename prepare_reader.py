"""Build the optional hosted pilot. The default reader runs directly against VRM."""
import argparse
from pathlib import Path
import json
import re
import shutil
from urllib.parse import urlsplit


def prepare(origin: str, out: Path) -> None:
    origin = origin.rstrip("/")
    url = urlsplit(origin)
    if (not re.fullmatch(r"https://[A-Za-z0-9.-]+(?::[0-9]{1,5})?", origin)
            or not url.hostname or len(origin) > 160 or url.port == 0):
        raise ValueError("Use the service HTTPS origin, without credentials, a path or a query.")
    _assemble(origin, out)


def _assemble(origin: str, out: Path) -> None:
    """Only the offline pairing tests use the unpinned (empty origin) overlay."""
    root = Path(__file__).resolve().parent
    pilot = root / "service" / "pilot"
    reader = root / "reader"
    if any(out.resolve().is_relative_to(folder) for folder in (reader, pilot)):
        raise ValueError("Keep the output outside both reader source folders.")
    key = 'local P={origin=""}'
    source = (pilot / "lib/prefs.lua").read_text(encoding="utf-8")
    if source.count(key) != 1:
        raise ValueError("Expected an unconfigured development reader.")
    out.mkdir(parents=True, exist_ok=False)
    # Only the renderer and artwork are shared. Never ship direct API or local
    # credential handling modules in a service-paired build.
    for src, paths in (
        (pilot, ("manifest.json", "index.lua", "lock.lua", "lang/en.tsv",
                 "lang/zh.tsv", "lib/screens.lua", "lib/link.lua")),
        (reader, ("assets/app_icon_s.png", "assets/victronink_l.png",
                  "assets/brand_header.png", "lib/ink.lua", "lib/board.lua")),
    ):
        for path in paths:
            dest = out / path
            dest.parent.mkdir(exist_ok=True)
            shutil.copyfile(src / path, dest)
    (out / "lib/prefs.lua").write_text(
        source.replace(key, "local P={origin="+json.dumps(origin)+"}"), encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin", help="The deployed HTTPS root used for ENERGY_ORIGIN.")
    parser.add_argument("destination", type=Path, help="New folder for the Studio project.")
    opts = parser.parse_args()
    try:
        prepare(opts.origin, opts.destination)
        print("Project ready for the official Studio preview in", opts.destination.resolve())
    except (ValueError, OSError) as err:
        parser.error(str(err))

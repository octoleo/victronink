"""Create a clean pilot project pinned to the public service origin, without secrets."""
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
    src = Path(__file__).resolve().parent / "reader"
    if out.resolve().is_relative_to(src):
        raise ValueError("Keep the output outside the original reader folder.")
    key = 'local P={origin=""}'
    source = (src / "lib/prefs.lua").read_text()
    if source.count(key) != 1:
        raise ValueError("Expected an unconfigured development reader.")
    out.mkdir(parents=True, exist_ok=False)
    for path in ["manifest.json","index.lua","lock.lua","assets/app_icon_s.png",
                 "lang/en.tsv","lang/zh.tsv","lib/ink.lua","lib/screens.lua",
                 "lib/link.lua","lib/board.lua"]:
        dest = out / path
        dest.parent.mkdir(exist_ok=True)
        shutil.copyfile(src / path, dest)
    (out / "lib/prefs.lua").write_text(
        source.replace(key, "local P={origin="+json.dumps(origin)+"}"), encoding="utf-8")
    print("Project ready for the official Studio preview in", out.resolve())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin", help="The deployed HTTPS root used for ENERGY_ORIGIN.")
    parser.add_argument("destination", type=Path, help="New folder for the Studio project.")
    opts = parser.parse_args()
    try:
        prepare(opts.origin, opts.destination)
    except (ValueError, OSError) as err:
        parser.error(str(err))

"""Assemble the 0.2.0 REST reader for previously configured installations."""
import argparse
from pathlib import Path
import shutil


def build(out):
    here = Path(__file__).resolve().parent
    base = here.parent / "reader"
    out = Path(out)
    out.mkdir(parents=True, exist_ok=False)
    for src, files in (
        (base, ("assets", "index.lua", "lock.lua", "lib/board.lua", "lib/ink.lua",
                "lib/prefs.lua", "lib/screens.lua")),
        (here, ("lang", "lib/link.lua", "lib/vrm.lua", "lib/signin.lua", "docs", "manifest.json")),
    ):
        for name in files:
            dest = out / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            if (src / name).is_dir():
                shutil.copytree(src / name, dest)
            else:
                shutil.copyfile(src / name, dest)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    build(parser.parse_args().output)

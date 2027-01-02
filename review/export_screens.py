"""Render README and store images from the Lua test recordings using Inter and Inkscape 1.4."""

from argparse import ArgumentParser
from pathlib import Path
import subprocess

import canvas


ROOT = Path(__file__).resolve().parents[1]


def export(frame, path, scale=1):
    scene = canvas.Canvas()
    scene.draw(frame)
    if scene.issues:
        raise ValueError(f"{frame} failed layout checks: {scene.issues}")
    target = ROOT / path
    target.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        [
            "inkscape", "--pipe", "--export-type=png", "--export-png-color-mode=RGB_8",
            "--export-background=white", "--export-background-opacity=1",
            f"--export-width={480 * scale}", f"--export-height={800 * scale}",
            f"--export-filename={target}",
        ],
        input="".join(scene.svg).encode("utf-8"),
        check=True,
    )


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("--store", action="store_true", help="Render store screenshots to dist/store")
    args = parser.parse_args()
    canvas.configure()
    if args.store:
        # The store requires the Pro screenshots before the Classic ones.
        for slot, (model, frame) in enumerate([
            ("pro", "board"), ("pro", "importing-4"), ("pro", "board-5"),
            ("classic", "focus2"), ("classic", "locked"),
        ], 1):
            export(frame, f"dist/store/{slot}-{model}.png", scale=3)
        raise SystemExit(0)
    # The sign-in frame number varies with the other tests. Show the prompt before pairing.
    signin = next(
        name for name, ops in canvas.recordings.items()
        if name.startswith("signin-") and any(
            op[0] == "text" and op[-1] == "Show QR code" for op in ops
        )
    )
    export("board", "art/dashboard.png")
    export("importing", "docs/screens/importing.png")
    export("unavailable", "docs/screens/partial.png")
    export("sparse-11-3-0", "docs/screens/three-cards.png")
    export("locked", "docs/screens/sleep.png")
    export("board-5", "docs/screens/settings.png")
    export("importing-4", "docs/screens/consumption.png")
    export(signin, "docs/screens/sign-in.png")

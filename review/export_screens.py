"""Render README images from the Lua test recordings using Inter and Inkscape 1.4."""

from pathlib import Path
import subprocess

import canvas


ROOT = Path(__file__).resolve().parents[1]


def export(frame, path):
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
            f"--export-filename={target}",
        ],
        input="".join(scene.svg).encode("utf-8"),
        check=True,
    )


if __name__ == "__main__":
    canvas.configure()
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

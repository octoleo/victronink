# Victronink offline walkthrough

Build a single HTML file with 25 navigable views. The generator runs the Lua drawing code through `tests/board_test.lua` with sample readings from `tests/illustration.lua`. It converts each frame to SVG, including the extra text passes for bold readings and the reader's packaged Victronink header. No script, font download, server, VRM account or Studio session is needed to view the file.

## Generate and check

Install Python 3.12 and Inter Regular. The walkthrough uses the same Lua runtime as the reader tests. Run these commands in the repository root using a Python virtual environment.

```bash
python3 -m pip install -r review/requirements.txt
python3 review/build.py --output ../victronink-review.html
python3 review/check.py ../victronink-review.html
```

The builder checks `--font`, then `VICTRONINK_FONT`, then Fontconfig for Inter. Pass a regular TTF with `--font` for repeatable font metrics across machines. The renderer approximates device typography. Keep generated files and fonts outside the source tree.

Open the HTML file locally. Choose a power scenario, open any card, follow the detail screens or preview the sleep screen from Settings. The awake toggle switches between two recorded frames. The installation, sign-out and refresh controls show the signed-in layout only. No device settings or connections change.

## Optional browser check

With Playwright and a local Chromium installation, test navigation offline at desktop and phone widths.

```bash
python3 -m pip install playwright==1.62.0
python3 review/check_browser.py ../victronink-review.html --chromium "$(command -v chromium)"
```

Omit `--chromium` to use Playwright's installed Chromium. The browser check exercises the walkthrough only. Check the actual reader and firmware separately.

## README illustrations

With the review requirements, Inter Regular and Inkscape 1.4 installed, run `python3 review/export_screens.py` from the repository root. It renders the Lua fixtures at 480 × 800 into `art/dashboard.png` and `docs/screens/`. The sign-in example stops before a QR code is requested. The script uses sample readings and needs no network connection.

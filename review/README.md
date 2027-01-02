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

## Store draft

Run `python3 review/export_screens.py --store` with the same dependencies to render the five 1440 × 2400 screenshots into `dist/store/`. Upload them in numeric order, three X4 Pro screens followed by two X4 Classic screens. They use the offline examples, including the Classic focus outline. Never upload a personal installation, account, QR code or approval screen.

The [listing fields](../docs/store/listing.json) are a manual-release draft. Studio offers English and Simplified Chinese as listing language tags. The installed interface follows the reader language and includes all 11 catalogs. The [privacy policy](../PRIVACY.md) must be available on the default branch before submitting.

For each release, update the version in the [reader manifest](../reader/manifest.json) and [client identifier](../reader/lib/client.lua) together. The tests compare the manifest against actual outgoing requests. Preserve the existing Studio project's app ID when syncing an update. A different app ID can change the storage binding. Verify the preview manifest and the saved cloud package separately before release.

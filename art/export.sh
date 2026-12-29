#!/bin/sh
# Build the three native-size e-ink resources with Inkscape 1.4.
set -eu
cd "$(dirname "$0")"
render() {
    name=$1
    shift
    inkscape energy.svg --export-background=white --export-background-opacity=1 \
        --export-png-color-mode=Gray_1 --export-png-use-dithering=false \
        --export-filename="../reader/assets/$name.png" "$@"
}
render brand_header --export-width=304 --export-height=36
# Center the cable on (92, 36.5) and leave room for the system's rounded corners.
render app_icon_s --export-id=cable --export-id-only --export-area=-11:-66.5:195:139.5 \
    --export-width=88 --export-height=88
render victronink_l --export-id=cable --export-id-only --export-area=-11:-40.75:195:113.75 \
    --export-width=200 --export-height=150

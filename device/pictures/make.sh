#!/bin/sh
# Draws the web UI's pictures that are not SVG again, into device/files: the icon from
# logo.svg, the two pictures of a router from router.svg. The web UI's own ones, which
# show Nokia's logo and router, lie under the same names (device/check-image.sh).
# Needs rsvg-convert and ImageMagick.
set -eu
cd "$(dirname "$0")"
W=../files/www/luci-static
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for s in 16 32 48; do rsvg-convert -w $s -h $s "$W/cortex/logo.svg" -o "$T/$s.png"; done
magick "$T/16.png" "$T/32.png" "$T/48.png" "$W/cortex/favicon.ico"
rsvg-convert -w 348 router.svg -o "$T/r.png"
magick "$T/r.png" -strip -define webp:lossless=true "$W/cortex/router.webp"
# without the antennas
magick "$T/r.png" -crop 268x212+40+228 +repage -strip -define webp:lossless=true "$W/resources/cortex/router-sm.webp"

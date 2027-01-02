#!/bin/sh
# Draws the web UI's pictures that are not SVG again, into device/files: the icon from
# logo.svg (GX Group's logo: notes/board-facts.md, "Pictures"), the two pictures of the router from router.png (GX's product picture, from the owner). The web UI's own ones, which
# show Nokia's logo and router, lie under the same names (device/check-image.sh).
# Needs rsvg-convert and ImageMagick.
set -eu
cd "$(dirname "$0")"
W=../files/www/luci-static
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for s in 16 32 48; do rsvg-convert -w $s -h $s "$W/cortex/logo.svg" -o "$T/$s.png"; done
magick "$T/16.png" "$T/32.png" "$T/48.png" "$W/cortex/favicon.ico"
# twice the size at which the pages show them
magick router.png -resize 1000x -strip -define webp:method=6 -quality 85 "$W/cortex/router.webp"
magick router.png -resize 285x235 -strip -define webp:method=6 -quality 88 "$W/resources/cortex/router-sm.webp"

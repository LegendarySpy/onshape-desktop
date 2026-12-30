#!/bin/sh
# Makes build/Onshape.icns and app/onshape.ico: Onshape's current favicon on graph paper. Offline, it
# uses the last favicon it fetched. Needs a Mac and rsvg-convert.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Onshape answers missing files with a web page, so the type is checked.
if curl -fsSL -m 15 -o "$tmp/favicon.png" https://cad.onshape.com/favicon.png && [ "$(file -b --mime-type "$tmp/favicon.png")" = image/png ]; then
    cp "$tmp/favicon.png" build/favicon.png
fi
[ -f build/favicon.png ] || { echo "Could not fetch Onshape's favicon." >&2; exit 1; }
logo=$(base64 -i build/favicon.png | tr -d '\n')

# draw SIZE FILE VIEWBOX. The dimension line is left out where it would blur.
draw() {
    from=tools/icon.svg
    [ "$1" -gt 32 ] || from=tools/icon-small.svg
    sed -e "s|FAVICON|$logo|" -e "s|viewBox=\"[^\"]*\"|viewBox=\"$3\"|" "$from" | rsvg-convert -w "$1" -h "$1" -o "$2"
}

mkdir "$tmp/Onshape.iconset"
for s in 16 32 128 256 512; do
    draw $s "$tmp/Onshape.iconset/icon_${s}x$s.png" "0 0 1024 1024"
    draw $((s * 2)) "$tmp/Onshape.iconset/icon_${s}x$s@2x.png" "0 0 1024 1024"
done
iconutil -c icns "$tmp/Onshape.iconset" -o build/Onshape.icns

# Windows icons have no margin around them.
for s in 16 24 32 48 64 128 256; do draw $s "$tmp/$s.png" "100 100 824 824"; done
python3 tools/ico.py app/onshape.ico "$tmp"/16.png "$tmp"/24.png "$tmp"/32.png "$tmp"/48.png "$tmp"/64.png "$tmp"/128.png "$tmp"/256.png

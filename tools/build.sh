#!/bin/sh
# Builds build/Onshape.app. Needs Blood 0.0.27 and rsvg-convert.
# Signing with a Developer ID, when there is one, keeps macOS permissions across rebuilds.
set -eu
cd "$(dirname "$0")/.."
PATH="$HOME/.blood/toolchains/v0.0.27:$PATH"
app=build/Onshape.app
mkdir -p build
blood build onshape.main -o build/onshape-bin
strip -x build/onshape-bin
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
mv build/onshape-bin "$app/Contents/MacOS/Onshape"
minos=$(vtool -show-build "$app/Contents/MacOS/Onshape" | awk '$1 == "minos" { print $2 }')
sed "s/MINOS/$minos/" tools/Info.plist > "$app/Contents/Info.plist"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/Onshape.iconset"
# Onshape's current favicon, or the last one fetched when offline. Its server answers missing files
# with a web page, so the type is checked.
if curl -fsSL -m 15 -o "$tmp/favicon.png" https://cad.onshape.com/favicon.png && [ "$(file -b --mime-type "$tmp/favicon.png")" = image/png ]; then
    cp "$tmp/favicon.png" build/favicon.png
fi
[ -f build/favicon.png ] || { echo "Could not fetch Onshape's favicon." >&2; exit 1; }
sed "s|FAVICON|$(base64 -i build/favicon.png | tr -d '\n')|" tools/icon.svg > "$tmp/icon.svg"
for s in 16 32 128 256 512; do
    rsvg-convert -w $s "$tmp/icon.svg" -o "$tmp/Onshape.iconset/icon_${s}x$s.png"
    rsvg-convert -w $((s * 2)) "$tmp/icon.svg" -o "$tmp/Onshape.iconset/icon_${s}x$s@2x.png"
done
iconutil -c icns "$tmp/Onshape.iconset" -o "$app/Contents/Resources/Onshape.icns"

id=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')
codesign --force --sign "${id:--}" "$app"
codesign --verify --strict "$app"
du -sh "$app"

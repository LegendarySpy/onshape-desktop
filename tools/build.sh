#!/bin/sh
# Builds build/Onshape.app, as VERSION or 1.0. Needs Blood 0.0.27 and rsvg-convert.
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
sed -e "s/MINOS/$minos/" -e "s/VERSION/${VERSION:-1.0}/" tools/Info.plist > "$app/Contents/Info.plist"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/Onshape.iconset"
tools/favicon.sh
sed "s|FAVICON|$(base64 -i build/favicon.png | tr -d '\n')|" tools/icon.svg > "$tmp/icon.svg"
for s in 16 32 128 256 512; do
    rsvg-convert -w $s "$tmp/icon.svg" -o "$tmp/Onshape.iconset/icon_${s}x$s.png"
    rsvg-convert -w $((s * 2)) "$tmp/icon.svg" -o "$tmp/Onshape.iconset/icon_${s}x$s@2x.png"
done
iconutil -c icns "$tmp/Onshape.iconset" -o "$app/Contents/Resources/Onshape.icns"

id=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ { print $2; exit }')
if [ -n "$id" ]; then
    codesign --force --options runtime --timestamp --sign "$id" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
du -sh "$app"

#!/bin/sh
# Saves Onshape's current favicon as build/favicon.png, or keeps the last one when offline. Its
# server answers missing files with a web page, so the type is checked.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
new=$(mktemp)
trap 'rm -f "$new"' EXIT
if curl -fsSL -m 15 -o "$new" https://cad.onshape.com/favicon.png && [ "$(file -b --mime-type "$new")" = image/png ]; then
    cp "$new" build/favicon.png
fi
[ -f build/favicon.png ] || { echo "Could not fetch Onshape's favicon." >&2; exit 1; }

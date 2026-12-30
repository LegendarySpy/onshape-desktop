#!/bin/sh
# Builds build/Onshape.exe on a Mac. Needs Blood 0.0.27, Rust (for its lld-link) and rsvg-convert.
# ~/.cache/winsdk holds include/ and lib/ copied from Visual Studio, the Windows SDK and the
# Microsoft.Web.WebView2 package.
set -eu
cd "$(dirname "$0")/.."
sdk=${WINSDK:-$HOME/.cache/winsdk}
lld=$(ls "$(rustc --print sysroot)"/lib/rustlib/*/bin/gcc-ld/lld-link)
PATH="$HOME/.blood/toolchains/v0.0.27:$(dirname "$lld"):$PATH"
export INCLUDE="$sdk/include/msvc;$sdk/include/ucrt;$sdk/include/um;$sdk/include/shared;$sdk/include/webview2"
export LIB="$sdk/lib/msvc;$sdk/lib/ucrt;$sdk/lib/um;$sdk/lib/webview2"
tools/favicon.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="144" height="144"><image width="144" height="144" xlink:href="data:image/png;base64,%s"/></svg>' "$(base64 -i build/favicon.png | tr -d '\n')" > "$tmp/icon.svg"
for s in 16 24 32 48 64 128 256; do rsvg-convert -w $s -h $s "$tmp/icon.svg" -o "$tmp/$s.png"; done
python3 tools/ico.py app/onshape.ico "$tmp"/16.png "$tmp"/24.png "$tmp"/32.png "$tmp"/48.png "$tmp"/64.png "$tmp"/128.png "$tmp"/256.png
blood build onshape.main --target windows-x64 -o build/Onshape.exe
ls -lh build/Onshape.exe | awk '{ print $5, $9 }'

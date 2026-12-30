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
tools/icon.sh
blood build onshape.main --target windows-x64 -o build/Onshape.exe
ls -lh build/Onshape.exe | awk '{ print $5, $9 }'

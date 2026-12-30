# How to build

You need [Blood](https://github.com/anomalyco/blood) 0.0.27. `blood test` runs the tests. Both builds fetch Onshape's current icon.

## Mac

Install the Xcode command line tools and `rsvg-convert` (`brew install librsvg`), then:

```sh
tools/build.sh
```

The app ends up in `build/Onshape.app`.

## Windows

The Windows app is built on a Mac too. It also needs Rust, for its linker, and a folder at `~/.cache/winsdk` with:

- `include/msvc` and `lib/msvc` from the Visual Studio C++ tools (x64)
- `include/ucrt`, `include/um`, `include/shared`, `lib/ucrt` and `lib/um` from the Windows SDK (x64), plus `EventToken.h` from its `winrt` folder in `include/um`
- `include/webview2` and `lib/webview2` from the [Microsoft.Web.WebView2](https://www.nuget.org/packages/Microsoft.Web.WebView2) package

```sh
tools/build-windows.sh
```

The app ends up in `build/Onshape.exe`.

To build on Windows itself, follow the steps in [build.yml](.github/workflows/build.yml). The icon, `app/onshape.ico`, still has to be made on a Mac with `tools/icon.sh`.

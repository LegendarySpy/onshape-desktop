# Onshape for Mac and Windows

Onshape in its own window, using the web view built into the system. Written in [Blood](https://github.com/anomalyco/blood) 0.0.27.

- `app/onshape.blood`: what stays in the app, what is remembered, and the Mac's menus
- `app/shell.js`: turns Onshape's toolbar into the title bar
- `app/mac.m`, `app/win.cpp`: the window and web view on each system

Both build on a Mac, with Onshape's current favicon as the icon:

- `tools/build.sh` makes `build/Onshape.app`
- `tools/build-windows.sh` makes `build/Onshape.exe`

`blood test` runs the tests.

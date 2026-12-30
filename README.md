# Onshape for Mac

Onshape in its own window, using the web view built into macOS. Written in [Blood](https://github.com/anomalyco/blood) 0.0.27.

- `app/onshape.blood`: menus, and which pages stay in the app
- `app/mac.m`: windows, tabs, exports and the web view

`tools/build.sh` makes `build/Onshape.app`, with Onshape's current favicon as the icon. `blood test` runs the tests.

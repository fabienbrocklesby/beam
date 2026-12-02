#!/bin/sh
# Builds libghostty (GhosttyKit.xcframework) and its resources from the pinned
# vendor/ghostty submodule. Needs Zig (see vendor/ghostty/build.zig.zon) and
# Xcode's Metal toolchain: xcodebuild -downloadComponent MetalToolchain
set -eu
cd "$(dirname "$0")/../vendor/ghostty"
zig build \
  -Demit-xcframework=true \
  -Demit-macos-app=false \
  -Dxcframework-target=native \
  -Doptimize=ReleaseFast

# libghostty-vt, which GhosttyKit does not export: beamd links it, and the
# phone will. Its own Apple build gives macOS (universal), iOS and the iOS
# simulator, installed under a temporary prefix so none of it lands in the
# tree. Needs the iOS platform: xcodebuild -downloadPlatform iOS
vt="$(mktemp -d)"
trap 'rm -rf "$vt"' EXIT
zig build \
  -Demit-lib-vt=true \
  -Demit-xcframework=true \
  -Doptimize=ReleaseFast \
  --prefix "$vt/out"

# SwiftPM links a prebuilt library only as an xcframework whose headers carry
# a module map, and it copies every xcframework's headers into one folder.
# Ghostty's own xcframework has its map at the top, where GhosttyKit's is, so
# each slice is given headers with the map in a folder named for the module,
# where clang also looks.
headers="$vt/headers"
mkdir -p "$headers/GhosttyVt"
cp -R "$vt/out/include/ghostty" "$headers/"
cat > "$headers/GhosttyVt/module.modulemap" <<'MAP'
module GhosttyVt {
    umbrella header "../ghostty/vt.h"
    export *
}
MAP
set --
for library in "$vt"/out/lib/ghostty-vt.xcframework/*/*.a; do
  set -- "$@" -library "$library" -headers "$headers"
done
rm -rf macos/GhosttyVt.xcframework
xcodebuild -create-xcframework "$@" -output macos/GhosttyVt.xcframework >/dev/null

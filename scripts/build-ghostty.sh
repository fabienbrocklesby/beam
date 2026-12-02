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
# Ghostty's build leaves out a platform whose SDK it cannot find, and says
# nothing, so a missing slice stops here rather than in a later iOS build.
set --
for slice in macos-arm64_x86_64 ios-arm64 ios-arm64-simulator; do
  for library in "$vt/out/lib/ghostty-vt.xcframework/$slice/"*.a; do
    if [ ! -f "$library" ]; then
      echo "error: libghostty-vt was built without $slice: is Xcode's iOS platform installed?" >&2
      exit 1
    fi
    set -- "$@" -library "$library" -headers "$headers"
  done
done
rm -rf macos/GhosttyVt.xcframework
xcodebuild -create-xcframework "$@" -output macos/GhosttyVt.xcframework >/dev/null

#!/bin/bash
set -eu
app="$1"
mkdir -p "$app/Contents/Helpers"
arches=()
for arch in $(lipo -archs "$app/Contents/MacOS/SpaceKeeper"); do
    arches+=(-arch "$arch")
done
clang "${arches[@]}" -mmacosx-version-min=26.0 -Wno-deprecated-declarations -fobjc-arc \
    -ISources/CGSPrivate/include AnchorHelper/main.m Sources/CGSPrivate/CGSPrivate.c -framework Cocoa -framework ApplicationServices \
    -o "$app/Contents/Helpers/SpaceKeeperAnchor"

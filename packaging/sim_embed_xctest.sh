#!/bin/bash
#
# Give a simulator build of the iCTRL runner the XCTest frameworks it needs.
#
#   packaging/sim_embed_xctest.sh <iCTRLUITests-Runner.app>
#
# iCTRL's project strips the XCTest frameworks Xcode embeds in a runner from
# every build (a device runner loads them from the Developer Disk Image). A
# simulator has no DDI, so this copies them back from the simulator platform:
# everything the runner, its .xctest and those frameworks link through @rpath
# that exists in the platform's Developer directory (the rest is in the OS).

set -euo pipefail

RUNNER="$(cd "$1" && pwd)"
DEV="$(xcrun --sdk iphonesimulator --show-sdk-platform-path)/Developer"
SEARCH=("$DEV/Library/Frameworks" "$DEV/Library/PrivateFrameworks" "$DEV/usr/lib")
FW="$RUNNER/Frameworks"
mkdir -p "$FW"

machos() {
    echo "$RUNNER/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$RUNNER/Info.plist")"
    find "$RUNNER/PlugIns" -maxdepth 2 -type f -perm -u+x 2>/dev/null
    find "$FW" -maxdepth 1 -name '*.dylib' 2>/dev/null
    for f in "$FW"/*.framework; do
        [ -d "$f" ] && echo "$f/$(basename "$f" .framework)"
    done
}

# @rpath/XCTest.framework/XCTest -> XCTest.framework, @rpath/libfoo.dylib -> libfoo.dylib
rpath_deps() {
    otool -L "$1" 2>/dev/null | awk 'NR>1 {print $1}' | sed -n 's#^@rpath/##p' | sed -E 's#^([^/]+\.framework)/.*#\1#'
}

changed=1
while [ "$changed" = 1 ]; do
    changed=0
    for bin in $(machos); do
        [ -f "$bin" ] || continue
        for dep in $(rpath_deps "$bin"); do
            [ -e "$FW/$dep" ] && continue
            src=""
            for dir in "${SEARCH[@]}"; do
                if [ -e "$dir/$dep" ]; then src="$dir/$dep"; break; fi
            done
            if [ -n "$src" ]; then
                cp -R "$src" "$FW/"
                echo "embedded $dep (for $(basename "$bin"))"
                changed=1
            fi
        done
    done
done

#!/bin/bash
#
# Put an iCTRL runner app into LiveContainer.app as the built-in runner.
#
#   packaging/embed_ictrl.sh <LiveContainer.app> <iCTRLUITests-Runner.app> [--simulator]
#
# The runner app is consumed (moved). It ends up in LiveContainer.app/Frameworks
# in three pieces, so that whoever installs the IPA signs all of them; see
# LiveContainer/LiveContainer/Tweaks/ICTRLRunnerSupport.m for how they are put
# back together on the device:
#
#   iCTRLRunnerApp.framework   the runner app, XCTRunner stub turned into a dylib
#   iCTRLUITests.framework     the .xctest bundle
#   libXCTCompatShim.dylib     iCTRL's back-compat shim for older XCTest (device builds)
#
# --simulator keeps the XCTest frameworks Xcode embeds in a simulator runner
# (a device runner has them stripped and loads them from the Developer Disk
# Image); they stay in iCTRLRunnerApp.framework/Frameworks and are copied along.
#
# Also adds what the runner needs to LiveContainer's Info.plist (ictrl URL
# scheme, continuous background mode, _ictrl._tcp Bonjour type).
#
# Needs macOS: PlistBuddy, ldid or codesign, dylibify (DYLIBIFY=path, else downloaded).

set -euo pipefail

APP="$(cd "$1" && pwd)"
RUNNER="$(cd "$2" && pwd)"
SIMULATOR=0
[ "${3:-}" = "--simulator" ] && SIMULATOR=1

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ICTRL_SRC="${ICTRL_SRC:-$ROOT/iCTRL}"
DYLIBIFY_URL="${DYLIBIFY_URL:-https://github.com/LiveContainer/dylibify/releases/download/1.0/dylibify}"
PB=/usr/libexec/PlistBuddy
PLIST_EDIT="python3 $ROOT/packaging/plist_edit.py"
FW="$APP/Frameworks"

log() { echo "==> $*"; }
fail() { echo "❌ $*" >&2; exit 1; }

adhoc_sign() {
    if command -v ldid >/dev/null; then
        ldid -S"" "$1"
    else
        codesign --force --sign - "$1"
    fi
}

if [ -z "${DYLIBIFY:-}" ]; then
    DYLIBIFY="$(mktemp -d)/dylibify"
    curl -fsSL -o "$DYLIBIFY" "$DYLIBIFY_URL"
    chmod +x "$DYLIBIFY"
fi

RUNNER_EXEC="$($PB -c 'Print :CFBundleExecutable' "$RUNNER/Info.plist")"
RUNNER_ID="$($PB -c 'Print :CFBundleIdentifier' "$RUNNER/Info.plist")"
XCTEST="$(find "$RUNNER/PlugIns" -maxdepth 1 -name '*.xctest' -type d | head -1)"
[ -n "$XCTEST" ] || fail "no .xctest in $RUNNER/PlugIns"
TEST_EXEC="$($PB -c 'Print :CFBundleExecutable' "$XCTEST/Info.plist")"
# ICTRLRunnerSupport.m looks for exactly these names.
[ "$TEST_EXEC" = "iCTRLUITests" ] || fail "unexpected test bundle executable '$TEST_EXEC'"
[ -f "$RUNNER/$RUNNER_EXEC" ] && [ -f "$XCTEST/$TEST_EXEC" ] || fail "runner binaries missing"

for existing in iCTRLRunnerApp.framework iCTRLUITests.framework libXCTCompatShim.dylib; do
    [ ! -e "$FW/$existing" ] || fail "$existing already exists in LiveContainer.app/Frameworks"
done

log "Embedding the iCTRL runner ($RUNNER_ID)"
mv "$XCTEST" "$FW/iCTRLUITests.framework"
# iCTRL's build gives the .xctest the runner's bundle id. As two separate
# bundles in Frameworks/ that is a duplicate id, and installd refuses the
# whole app ("Found bundle ... with the same identifier"). Any unique id does
# here: ICTRLRunnerSupport.m sets both to LiveContainer's real one in the
# runner bundle it assembles before launch.
$PB -c "Set :CFBundleIdentifier $RUNNER_ID.xctest" "$FW/iCTRLUITests.framework/Info.plist"
if [ -f "$RUNNER/Frameworks/libXCTCompatShim.dylib" ]; then
    mv "$RUNNER/Frameworks/libXCTCompatShim.dylib" "$FW/libXCTCompatShim.dylib"
fi
if [ "$SIMULATOR" = 0 ]; then
    # Anything left here would be loaded from the assembled bundle on the
    # device without having been signed by the installer.
    if [ -d "$RUNNER/Frameworks" ] && [ -n "$(ls -A "$RUNNER/Frameworks")" ]; then
        fail "unexpected files in the runner's Frameworks: $(ls "$RUNNER/Frameworks")"
    fi
    rm -rf "$RUNNER/Frameworks"
fi
rm -rf "$RUNNER/PlugIns" "$RUNNER/_CodeSignature" "$RUNNER/embedded.mobileprovision"
mv "$RUNNER" "$FW/iCTRLRunnerApp.framework"
RA="$FW/iCTRLRunnerApp.framework"

# LiveContainer dlopen()s the guest's main executable, so the XCTRunner stub
# becomes a dylib, exactly like the built-in SideStore's executable.
"$DYLIBIFY" "$RA/$RUNNER_EXEC" "$RA/$RUNNER_EXEC.dylib"
mv "$RA/$RUNNER_EXEC.dylib" "$RA/$RUNNER_EXEC"
chmod +x "$RA/$RUNNER_EXEC"
adhoc_sign "$RA/$RUNNER_EXEC"

# XCTest dlopen()s the test bundle, and dyld resolves the bundle's @rpath
# dependencies (XCUIAutomation, libXCTestSwiftSupport, ...) with the bundle's
# own LC_RPATHs plus the main executable's. In the stand-alone runner the main
# executable is the runner stub, whose rpaths point into the Developer Disk
# Image; inside LiveContainer it is LiveContainer. So the test bundle gets the
# stub's absolute rpaths. A simulator build needs none of this: XCTest is
# embedded there and found through @executable_path, and these paths exist
# only on a device with a Developer Disk Image mounted.
rpaths() { otool -l "$1" | awk '$1 == "cmd" && $2 == "LC_RPATH" { getline; getline; print $2 }'; }
TB_BIN="$FW/iCTRLUITests.framework/$TEST_EXEC"
if [ "$SIMULATOR" = 0 ]; then
    added=0
    for rp in $(rpaths "$RA/$RUNNER_EXEC"); do
        case "$rp" in @*) continue ;; esac
        # (no pipe into grep -q here: with pipefail, grep closing the pipe
        # early makes the pipeline fail although it matched)
        have="$(rpaths "$TB_BIN")"
        if ! grep -qxF "$rp" <<<"$have"; then
            install_name_tool -add_rpath "$rp" "$TB_BIN" || fail "could not add rpath $rp to the test bundle"
            log "test bundle: added rpath $rp"
            added=1
        fi
    done
    [ "$added" = 0 ] || adhoc_sign "$TB_BIN"
fi

cp "$ROOT/packaging/ictrl/LCAppInfo.plist" "$RA/LCAppInfo.plist"
$PLIST_EDIT set "$RA/LCAppInfo.plist" "LCOrignalBundleIdentifier=$RUNNER_ID"

ICTRL_VERSION="$(sed -nE 's/.*static let serverVersion = "([^"]+)".*/\1/p' "$ICTRL_SRC/iCTRLKit/RPCMethod.swift" | head -1)"
ICTRL_COMMIT="${ICTRL_COMMIT:-$(cat "$ROOT/packaging/ictrl/UPSTREAM_COMMIT" 2>/dev/null || echo unknown)}"
$PLIST_EDIT set "$RA/Info.plist" \
    "ICTRLServerVersion=${ICTRL_VERSION:-unknown}" \
    "ICTRLSourceCommit=$ICTRL_COMMIT"

$PLIST_EDIT ictrl "$APP"
log "iCTRL runner ${ICTRL_VERSION:-?} → Frameworks/iCTRLRunnerApp.framework"

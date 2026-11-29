#!/bin/bash
#
# Package LiveContainer with the iCTRL runner built in, with and without the
# built-in SideStore.
#
#   packaging/package_ipa.sh <LiveContainer.xcarchive> <iCTRLUITests-Runner.ipa> <out-dir>
#
# Produces in <out-dir>:
#   LiveContainer+SideStore+iCTRL.ipa   LiveContainer + built-in SideStore + iCTRL runner
#   LiveContainer+iCTRL.ipa             LiveContainer + iCTRL runner (no SideStore)
#
# The SideStore part follows LiveContainer's own .github/build_github.sh. The
# iCTRL runner goes into LiveContainer.app/Frameworks in three pieces, so that
# whoever installs the IPA signs all of them (see
# LiveContainer/LiveContainer/Tweaks/ICTRLRunnerSupport.m for how they are put
# back together on the device):
#
#   iCTRLRunnerApp.framework   the runner app, XCTRunner stub turned into a dylib
#   iCTRLUITests.framework     the .xctest bundle
#   libXCTCompatShim.dylib     iCTRL's back-compat shim for older XCTest
#
# Needs macOS: PlistBuddy, ldid (brew), dylibify (downloaded).

set -euo pipefail

ARCHIVE="$(cd "$1" && pwd)"
RUNNER_IPA="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
mkdir -p "$3"
OUT_DIR="$(cd "$3" && pwd)"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LC_SRC="$ROOT/LiveContainer"
ICTRL_SRC="${ICTRL_SRC:-$ROOT/iCTRL}"
SIDESTORE_IPA_URL="${SIDESTORE_IPA_URL:-https://github.com/LiveContainer/SideStore/releases/download/nightly/SideStore.ipa}"
DYLIBIFY_URL="${DYLIBIFY_URL:-https://github.com/LiveContainer/dylibify/releases/download/1.0/dylibify}"
PB=/usr/libexec/PlistBuddy
PLIST_EDIT="python3 $ROOT/packaging/plist_edit.py"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"

log() { echo "==> $*"; }
fail() { echo "❌ $*" >&2; exit 1; }

zip_payload() {
    local name="$1"
    rm -f "$OUT_DIR/$name"
    zip -qry "$OUT_DIR/$name" Payload -x "._*" -x "*.DS_Store" -x "__MACOSX*"
    log "wrote $name ($(du -h "$OUT_DIR/$name" | cut -f1 | tr -d ' '))"
}

# ── Tools ─────────────────────────────────────────────────────────────────
command -v ldid >/dev/null || brew install ldid
curl -fsSL -o dylibify "$DYLIBIFY_URL"
chmod +x dylibify

# ── LiveContainer ─────────────────────────────────────────────────────────
log "Copying LiveContainer.app out of the archive"
cp -R "$ARCHIVE/Products/Applications" Payload
APP="$WORK/Payload/LiveContainer.app"
FW="$APP/Frameworks"
[ -d "$APP" ] || fail "LiveContainer.app not found in $ARCHIVE"

# ── iCTRL runner ──────────────────────────────────────────────────────────
log "Embedding the iCTRL runner from $(basename "$RUNNER_IPA")"
mkdir ictrl
unzip -q "$RUNNER_IPA" -d ictrl
RUNNER="$(find ictrl/Payload -maxdepth 1 -name '*.app' -type d | head -1)"
[ -n "$RUNNER" ] || fail "no .app in $RUNNER_IPA"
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

mv "$XCTEST" "$FW/iCTRLUITests.framework"
if [ -f "$RUNNER/Frameworks/libXCTCompatShim.dylib" ]; then
    mv "$RUNNER/Frameworks/libXCTCompatShim.dylib" "$FW/libXCTCompatShim.dylib"
fi
# Everything left in the runner's Frameworks would be loaded from the
# assembled bundle on the device without being signed by the installer.
if [ -d "$RUNNER/Frameworks" ] && [ -n "$(ls -A "$RUNNER/Frameworks")" ]; then
    fail "unexpected files in the runner's Frameworks: $(ls "$RUNNER/Frameworks")"
fi
rm -rf "$RUNNER/Frameworks" "$RUNNER/PlugIns" "$RUNNER/_CodeSignature" "$RUNNER/embedded.mobileprovision"
mv "$RUNNER" "$FW/iCTRLRunnerApp.framework"
RA="$FW/iCTRLRunnerApp.framework"

# LiveContainer dlopen()s the guest's main executable, so the XCTRunner stub
# becomes a dylib, exactly like SideStore's executable below.
./dylibify "$RA/$RUNNER_EXEC" "$RA/$RUNNER_EXEC.dylib"
mv "$RA/$RUNNER_EXEC.dylib" "$RA/$RUNNER_EXEC"
chmod +x "$RA/$RUNNER_EXEC"
ldid -S"" "$RA/$RUNNER_EXEC"

cp "$ROOT/packaging/ictrl/LCAppInfo.plist" "$RA/LCAppInfo.plist"
$PLIST_EDIT set "$RA/LCAppInfo.plist" "LCOrignalBundleIdentifier=$RUNNER_ID"

ICTRL_VERSION="$(sed -nE 's/.*static let serverVersion = "([^"]+)".*/\1/p' "$ICTRL_SRC/iCTRLKit/RPCMethod.swift" | head -1)"
ICTRL_COMMIT="${ICTRL_COMMIT:-$(cat "$ROOT/packaging/ictrl/UPSTREAM_COMMIT" 2>/dev/null || echo unknown)}"
$PLIST_EDIT set "$RA/Info.plist" \
    "ICTRLServerVersion=${ICTRL_VERSION:-unknown}" \
    "ICTRLSourceCommit=$ICTRL_COMMIT"
log "iCTRL runner ${ICTRL_VERSION:-?} ($RUNNER_ID) → Frameworks/iCTRLRunnerApp.framework"

$PLIST_EDIT ictrl "$APP"

# ── LiveContainer+iCTRL.ipa (no SideStore) ────────────────────────────────
mkdir tmp
mv "$FW/SideStoreSupport.framework" tmp/
zip_payload "LiveContainer+iCTRL.ipa"
mv tmp/SideStoreSupport.framework "$FW/"

# ── SideStore (as in LiveContainer/.github/build_github.sh) ───────────────
log "Embedding SideStore from $SIDESTORE_IPA_URL"
$PLIST_EDIT sidestore "$APP"

curl -fsSL -o tmp/SideStore.ipa "$SIDESTORE_IPA_URL"
(cd tmp && unzip -q SideStore.ipa)

SS="$FW/SideStoreApp.framework"
mv tmp/Payload/SideStore.app "$SS"
./dylibify "$SS/SideStore" "$SS/SideStore.dylib"
rm "$SS/SideStore"
mv "$SS/SideStore.dylib" "$SS/SideStore"
ldid -S"" "$SS/SideStore"
cp "$LC_SRC/.github/sidelc/LCAppInfo.plist" "$SS/"

# intents
cp "$SS/Intents.intentdefinition" "$APP/"
cp "$SS/ViewApp.intentdefinition" "$APP/"
cp -r "$SS/Metadata.appintents" "$APP/Metadata.appintents"
sed -i '' 's/9SideStore20RefreshAllAppsIntentV/16SideStoreSupport20RefreshAllAppsIntentV/g' "$APP/Metadata.appintents/extract.actionsdata"
sed -i '' 's/9SideStore26RefreshAllAppsWidgetIntentV/16SideStoreSupport26RefreshAllAppsWidgetIntentV/g' "$APP/Metadata.appintents/extract.actionsdata"

# AltWidgetExtension
WIDGET="$APP/PlugIns/LiveWidgetExtension.appex"
mv "$SS/PlugIns/AltWidgetExtension.appex" "$WIDGET"
$PB -c "Set :CFBundleIdentifier com.kdt.livecontainer.LiveWidget" "$WIDGET/Info.plist"
$PB -c "Set :CFBundleExecutable LiveWidgetExtension" "$WIDGET/Info.plist"
mv "$WIDGET/AltWidgetExtension" "$WIDGET/LiveWidgetExtension"
ldid -S"$LC_SRC/.github/sidelc/LiveWidgetExtension_adhoc.xml" "$WIDGET/LiveWidgetExtension"

zip_payload "LiveContainer+SideStore+iCTRL.ipa"

# ── Summary ───────────────────────────────────────────────────────────────
echo
echo "Frameworks/ of LiveContainer+SideStore+iCTRL:"
ls -1 "$FW"
echo
echo "iCTRL pieces:"
for f in "$RA/$RUNNER_EXEC" "$FW/iCTRLUITests.framework/$TEST_EXEC" "$FW/libXCTCompatShim.dylib"; do
    [ -e "$f" ] || continue
    printf '  %-60s %s\n' "${f#"$APP/"}" "$(file -b "$f" | cut -c1-60)"
done

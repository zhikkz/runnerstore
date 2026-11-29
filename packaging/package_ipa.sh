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
# The SideStore part follows LiveContainer's own .github/build_github.sh; the
# iCTRL runner is embedded by packaging/embed_ictrl.sh.
#
# Needs macOS: PlistBuddy, ldid (brew), dylibify (downloaded).

set -euo pipefail

ARCHIVE="$(cd "$1" && pwd)"
RUNNER_IPA="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
mkdir -p "$3"
OUT_DIR="$(cd "$3" && pwd)"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LC_SRC="$ROOT/LiveContainer"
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
DYLIBIFY="$WORK/dylibify" "$ROOT/packaging/embed_ictrl.sh" "$APP" "$RUNNER"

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
for f in "$FW/iCTRLRunnerApp.framework/iCTRLUITests-Runner" "$FW/iCTRLUITests.framework/iCTRLUITests" "$FW/libXCTCompatShim.dylib"; do
    [ -e "$f" ] || continue
    printf '  %-55s %s\n' "${f#"$APP/"}" "$(lipo -archs "$f" 2>/dev/null) $(otool -hv "$f" | awk 'NR>2 {print $5}' | sort -u | tr '\n' ' ')"
done

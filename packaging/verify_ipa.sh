#!/bin/bash
#
# Static checks on a packaged LiveContainer IPA with the built-in iCTRL runner.
#
#   packaging/verify_ipa.sh <ipa> [--sidestore]
#
# Prints one line per check and exits non-zero if any fails. Needs macOS
# (otool, nm, codesign, plutil).

set -uo pipefail

IPA="$1"
SIDESTORE=0
[ "${2:-}" = "--sidestore" ] && SIDESTORE=1
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
unzip -q "$IPA" -d "$WORK"
APP="$WORK/Payload/LiveContainer.app"
FW="$APP/Frameworks"
RA="$FW/iCTRLRunnerApp.framework"
TB="$FW/iCTRLUITests.framework"

failures=0
ok() { echo "✅ $*"; }
bad() { echo "❌ $*"; failures=$((failures + 1)); }
check() {
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then ok "$desc"; else bad "$desc"; fi
}
has() { grep -q -- "$1"; }

echo "== $(basename "$IPA")"

# ── runner pieces ─────────────────────────────────────────────────────────
check "runner app at Frameworks/iCTRLRunnerApp.framework" test -f "$RA/Info.plist"
check "runner LCAppInfo.plist" test -f "$RA/LCAppInfo.plist"
EXEC="$(plutil -extract CFBundleExecutable raw "$RA/Info.plist" 2>/dev/null || echo missing)"
check "runner executable ($EXEC)" test -f "$RA/$EXEC"
check "runner executable is a dylib" sh -c "otool -hv '$RA/$EXEC' | grep -q DYLIB"
check "runner executable keeps LC_MAIN" sh -c "otool -l '$RA/$EXEC' | grep -q LC_MAIN"
check "runner links @rpath/XCTest.framework" sh -c "otool -L '$RA/$EXEC' | grep -q '@rpath/XCTest.framework/XCTest'"
check "runner rpath has @executable_path/Frameworks" sh -c "otool -l '$RA/$EXEC' | grep -A2 LC_RPATH | grep -q '@executable_path/Frameworks'"
check "runner rpath has /System/Developer/Library/Frameworks" sh -c "otool -l '$RA/$EXEC' | grep -A2 LC_RPATH | grep -q '/System/Developer/Library/Frameworks'"
# Inside LiveContainer the test bundle cannot lean on the runner stub's rpaths
# (the stub is not the main executable), so it must carry the DDI ones itself.
rpaths() { otool -l "$1" | awk '$1 == "cmd" && $2 == "LC_RPATH" { getline; getline; print $2 }'; }
echo "   runner rpaths:      $(rpaths "$RA/$EXEC" | tr '\n' ' ')"
echo "   test bundle rpaths: $(rpaths "$TB/iCTRLUITests" | tr '\n' ' ')"
echo "   test bundle @rpath dependencies: $(otool -L "$TB/iCTRLUITests" | awk 'NR > 1 && $1 ~ /^@rpath/ { sub("@rpath/", "", $1); printf "%s ", $1 }')"
missing=""
tb_rpaths="$(rpaths "$TB/iCTRLUITests")"
for rp in $(rpaths "$RA/$EXEC"); do
    case "$rp" in @*) continue ;; esac
    grep -qxF "$rp" <<<"$tb_rpaths" || missing="$missing $rp"
done
check "test bundle has the runner's Developer Disk Image rpaths${missing:+ (missing:$missing)}" test -z "$missing"
# ad-hoc signed after dylibify (like the built-in SideStore); the installer re-signs it
check "runner executable has a code signature" codesign -d "$RA/$EXEC"
check "no PlugIns left inside the runner app" test ! -e "$RA/PlugIns"
check "test bundle at Frameworks/iCTRLUITests.framework" test -f "$TB/iCTRLUITests"
check "test bundle is an MH_BUNDLE" sh -c "otool -hv '$TB/iCTRLUITests' | grep -q BUNDLE"
check "test bundle carries SKILL.md" test -f "$TB/SKILL.md"
check "test bundle defines the iCTRLUITests test case" sh -c "nm '$TB/iCTRLUITests' | grep -q 'iCTRLUITests'"
if otool -L "$RA/$EXEC" | grep -q libXCTCompatShim; then
    check "compat shim at Frameworks/libXCTCompatShim.dylib (runner links it)" test -f "$FW/libXCTCompatShim.dylib"
    check "compat shim has a code signature" codesign -d "$FW/libXCTCompatShim.dylib"
fi

# ── LiveContainer code ────────────────────────────────────────────────────
SHARED="$FW/LiveContainerShared.framework/LiveContainerShared"
SWIFTUI="$FW/LiveContainerSwiftUI.framework/LiveContainerSwiftUI"
TWEAKLOADER="$FW/TweakLoader.dylib"
check "LiveContainerShared exports LCICTRLRunnerPrepareBundle" sh -c "nm -gU '$SHARED' | grep -q _LCICTRLRunnerPrepareBundle"
check "LiveContainerShared has the isICTRLRunner category method" sh -c "strings '$SHARED' | grep -qx isICTRLRunner"
check "TweakLoader has LCOpenICTRLRunnerURL" sh -c "nm '$TWEAKLOADER' | grep -q LCOpenICTRLRunnerURL"
check "TweakLoader has the runner overlay" sh -c "strings '$TWEAKLOADER' | grep -q lc.ictrl.overlay.title"
check "LiveContainerSwiftUI has BuiltInICTRLRunnerAppInfo" sh -c "strings '$SWIFTUI' | grep -q BuiltInICTRLRunnerAppInfo"
check "LiveContainerSwiftUI launches builtinICTRLRunner" sh -c "strings '$SWIFTUI' | grep -q builtinICTRLRunner"
for lang in en zh-Hans zh-Hant; do
    check "$lang strings include lc.ictrl.start" sh -c "plutil -p '$APP/$lang.lproj/Localizable.strings' | grep -q lc.ictrl.start"
done

# ── property lists ────────────────────────────────────────────────────────
python3 - "$APP" "$SIDESTORE" "$ROOT" <<'PY' || failures=$((failures + 1))
import plistlib, re, sys
app, sidestore, root = sys.argv[1], sys.argv[2] == "1", sys.argv[3]
bad = 0
def check(cond, desc):
    global bad
    print(("✅ " if cond else "❌ ") + desc)
    bad += 0 if cond else 1
def load(path):
    with open(path, "rb") as f:
        return plistlib.load(f)

info = load(app + "/Info.plist")
schemes = [s for t in info.get("CFBundleURLTypes", []) for s in t.get("CFBundleURLSchemes", [])]
check(schemes[:1] == ["livecontainer"], "livecontainer is still the first URL scheme")
check("ictrl" in schemes, "ictrl URL scheme registered")
check("continuous" in info.get("UIBackgroundModes", []), "continuous background mode")
check("_ictrl._tcp" in info.get("NSBonjourServices", []), "_ictrl._tcp Bonjour service")
if sidestore:
    check("sidestore" in schemes, "sidestore URL scheme registered")
    check("group.com.SideStore.SideStore" in info.get("ALTAppGroups", []), "ALTAppGroups for SideStore")

runner = load(app + "/Frameworks/iCTRLRunnerApp.framework/Info.plist")
lcinfo = load(app + "/Frameworks/iCTRLRunnerApp.framework/LCAppInfo.plist")
test = load(app + "/Frameworks/iCTRLUITests.framework/Info.plist")
version = runner.get("ICTRLServerVersion")
check(version not in (None, "unknown"), f"runner version stamped ({version}, {runner.get('ICTRLSourceCommit', '?')[:7]})")
scenes = runner.get("UIApplicationSceneManifest", {}).get("UISceneConfigurations", {}).get("UIWindowSceneSessionRoleApplication", [])
check(any(s.get("UISceneDelegateClassName") == "_XCTRunnerAppDelegate" for s in scenes), "runner keeps the XCTRunner scene delegate")
check("continuous" in runner.get("UIBackgroundModes", []), "runner Info.plist declares continuous (source of the LiveContainer key)")
check(lcinfo.get("LCOrignalBundleIdentifier") == runner.get("CFBundleIdentifier"), f"LCOrignalBundleIdentifier = {lcinfo.get('LCOrignalBundleIdentifier')}")
check(lcinfo.get("dontSign") is True and lcinfo.get("doUseLCBundleId") is True and lcinfo.get("LCPatchRevision", 0) >= 7,
      "LCAppInfo: dontSign, doUseLCBundleId, LCPatchRevision")
check(lcinfo.get("MultitaskSpecified") == 1 and lcinfo.get("dontInjectTweakLoader") is True and lcinfo.get("fixLocalNotification") is True,
      "LCAppInfo: never multitask, no user tweaks, local notification fix")
swift = open(root + "/LiveContainer/LiveContainerSwiftUI/Models/BuiltInICTRLRunnerAppInfo.swift").read()
folder = re.search(r'containerFolderName = "([^"]+)"', swift).group(1)
check(lcinfo.get("LCDataUUID") == folder and lcinfo["LCContainers"][0]["folderName"] == folder,
      "LCDataUUID matches BuiltInICTRLRunnerAppInfo.containerFolderName")
check(test.get("CFBundleExecutable") == "iCTRLUITests" and test.get("CFBundlePackageType") == "BNDL", "test bundle Info.plist")

# installd refuses an app with two nested bundles sharing a bundle identifier
import os
ids = {}
for dirpath, dirnames, filenames in os.walk(app):
    if os.path.splitext(dirpath)[1] in (".app", ".appex", ".framework", ".xctest", ".bundle") and "Info.plist" in filenames:
        try:
            bid = load(os.path.join(dirpath, "Info.plist")).get("CFBundleIdentifier")
        except Exception:
            continue
        if bid:
            ids.setdefault(bid, []).append(os.path.relpath(dirpath, os.path.dirname(app)))
dupes = {k: v for k, v in ids.items() if len(v) > 1}
ours = {k: v for k, v in dupes.items() if any("iCTRL" in p for p in v)}
check(not ours, f"iCTRL bundles have unique bundle identifiers ({sum(len(v) for v in ids.values())} bundles in the app)"
      + (f": duplicates {ours}" if ours else ""))
for k, v in dupes.items():
    if k not in ours:
        print(f"⚠️ duplicate bundle identifier {k} (not from iCTRL): {v}")
sys.exit(1 if bad else 0)
PY

if [ "$SIDESTORE" = 1 ]; then
    check "SideStoreApp.framework with LCAppInfo.plist" test -f "$FW/SideStoreApp.framework/LCAppInfo.plist"
    check "SideStoreSupport.framework" test -d "$FW/SideStoreSupport.framework"
    check "LiveWidgetExtension.appex" test -f "$APP/PlugIns/LiveWidgetExtension.appex/LiveWidgetExtension"
else
    check "no SideStoreSupport.framework" test ! -e "$FW/SideStoreSupport.framework"
fi

echo
if [ "$failures" -gt 0 ]; then
    echo "❌ $failures check(s) failed"
    exit 1
fi
echo "✅ all checks passed"

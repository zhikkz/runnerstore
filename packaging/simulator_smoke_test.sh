#!/bin/bash
#
# End-to-end test of the built-in iCTRL runner, on an iOS simulator.
#
#   packaging/simulator_smoke_test.sh <LiveContainer.app> <driver.app> <out-dir>
#
# <LiveContainer.app> is a simulator build with the runner embedded the way the
# IPA has it. <driver.app> is a second, stand-alone iCTRL runner on another
# port: it plays the user's finger, because the runner inside LiveContainer
# cannot inspect or tap its own process.
#
#   1. LiveContainer starts with selected = builtinICTRLRunner (what the iCTRL
#      button leaves behind). The runner has to come up inside LiveContainer's
#      process, pair (ICTRL_ALLOW_AUTH_ONCE=1 approves it without a tap) and
#      drive the device through XCUITest: device_info, screenshot, page_source.
#   2. ictrl://start, opened while the runner runs, has to reach the runner.
#   3. The runner page LiveContainer shows in front of the runner: on screen,
#      "Keep Running in Background", reopening LiveContainer, and "Back to
#      LiveContainer" → "Stop Runner", which has to end in LiveContainer's UI.
#   4. The iCTRL button in My Apps → "Start iCTRL Runner": the runner has to
#      come up again and accept the key paired in step 1.
#
# Everything worth reading is printed to stdout; logs and screenshots are left
# in <out-dir>. Exits non-zero if any check failed.

set -uo pipefail

APP="$(cd "$1" && pwd)"
DRIVER_APP="$(cd "$2" && pwd)"
mkdir -p "$3"
OUT="$(cd "$3" && pwd)"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLIENT="$ROOT/iCTRL/Scripts/ictrl_rpc.py"
PORT=8200
DRIVER_PORT=8300
BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"
DRIVER_BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DRIVER_APP/Info.plist")"
RUNNER_CONTAINER=5D0C7E2A-1C7A-4B1E-9C3A-1C7A0000C7A1
mkdir -p "$OUT/client-home" "$OUT/driver-home"
touch "$OUT/.start"

RESULTS=()
section() { echo; echo "──── $* ────"; }
ok() { echo "✅ $*"; RESULTS+=("✅ $*"); }
bad() { echo "❌ $*"; RESULTS+=("❌ $*"); }
note() { echo "ℹ️ $*"; }

# JSON-RPC to the runner inside LiveContainer / to the driver. Separate homes:
# the client caches one key per device, and both runners are the same device.
rpc() { HOME="$OUT/client-home" python3 "$CLIENT" --host "127.0.0.1:$PORT" "$@"; }
drv() { HOME="$OUT/driver-home" python3 "$CLIENT" --host "127.0.0.1:$DRIVER_PORT" "$@"; }
# The client exits 0 on RPC errors too, so look at the reply. jtrue <expr> <file>
# evaluates <expr> with r = the reply's result.
jtrue() {
    python3 -c '
import json, sys
try:
    d = json.load(open(sys.argv[2]))
except Exception:
    sys.exit(1)
if "error" in d or "result" not in d:
    sys.exit(1)
r = d["result"] if isinstance(d["result"], dict) else {}
sys.exit(0 if eval(sys.argv[1]) else 1)' "$1" "$2" 2>/dev/null
}
rpc_ok() { jtrue True "$1"; }
up() { curl -sf -m 3 "http://127.0.0.1:$1/schema" -o "${2:-/dev/null}"; }
wait_up() {   # port seconds
    local i
    for i in $(seq 1 $(($2 / 2))); do up "$1" && return 0; sleep 2; done
    return 1
}
wait_down() { # port seconds
    local i
    for i in $(seq 1 $(($2 / 2))); do up "$1" || return 0; sleep 2; done
    return 1
}
slug() { tr -c 'A-Za-z0-9\n' _ <<<"$1"; }
# LiveContainer's UI, through the driver
lc_find() {   # label [element_type] — the element exists in LiveContainer's UI
    local out="$OUT/find-$(slug "$1").json"
    drv call find_element "{\"element_id\":\"$1\",\"bundle_id\":\"$BID\"${2:+,\"element_type\":\"$2\"}}" >"$out" 2>&1
    jtrue 'r.get("exists")' "$out"
}
lc_tap() {    # label [extra JSON members]
    local out="$OUT/tap-$(slug "$1").json"
    drv call find_and_tap "{\"element_id\":\"$1\",\"bundle_id\":\"$BID\",\"settle\":false${2:+,$2}}" >"$out" 2>&1
    rpc_ok "$out" || { echo "   find_and_tap $1:"; tail -n 4 "$out" | sed 's/^/   /'; return 1; }
}
lc_tree() {   # file
    drv call page_source "{\"bundle_id\":\"$BID\",\"visible_only\":true}" >"$1" 2>&1
}
ocr_count() { # text file — how often the driver reads <text> on screen (OCR), "?" if it can't
    drv call screen_text "{\"element_id\":\"$1\"}" >"$2" 2>&1
    python3 -c '
import json, sys
try:
    r = json.load(open(sys.argv[1]))["result"]
    # matches the runner counts as system overlays (status bar, banners) included
    print(len(r.get("items") or []) + len(r.get("overlay_text") or []))
except Exception:
    print("?")' "$2"
}
lc_running() { xcrun simctl spawn "$UDID" launchctl list 2>/dev/null | grep -q "UIKitApplication:$BID\["; }
lc_selected() { xcrun simctl spawn "$UDID" defaults read "$LC_DEFAULTS" selected 2>/dev/null; }
# Error alerts LiveContainer raises at start-up (e.g. about its signature, on a
# simulator) cover My Apps; log and close them.
lc_dismiss_alerts() {
    local i
    for i in 1 2 3; do
        lc_find OK button || return 0
        lc_tree "$OUT/alert-$i.json"
        note "LiveContainer shows an alert, closing it:"
        head -c 1500 "$OUT/alert-$i.json"; echo
        lc_tap OK '"element_type":"button"' || return 1
        sleep 1
    done
}
# The runner asks for notification permission on its first start. iOS shows
# the prompt once LiveContainer is in front and, until someone answers it,
# LiveContainer is not active (so no runner page) and covered. Answer it the
# way the README tells users to.
answer_prompts() {
    local i
    for i in 1 2 3; do
        drv call find_and_tap '{"element_id":"Allow","element_type":"button","bundle_id":"com.apple.springboard","settle":false}' >"$OUT/allow-$i.json" 2>&1
        rpc_ok "$OUT/allow-$i.json" || return 0
        note "answered a system permission prompt with Allow"
        sleep 2
    done
}

UDID="$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
best = None
for runtime, devices in json.load(sys.stdin)["devices"].items():
    m = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not m:
        continue
    version = (int(m[1]), int(m[2]))
    for dev in devices:
        if dev["name"].startswith("iPhone") and (best is None or version > best[0]):
            best = (version, dev["udid"], dev["name"])
if not best:
    sys.exit("no iPhone simulator available")
print(best[1])
print("simulator: %s, iOS %d.%d" % (best[2], *best[0]), file=sys.stderr)
')" || exit 1

LAUNCH_PID=""
DRIVER_PID=""
cleanup() {
    [ -n "$LAUNCH_PID" ] && kill "$LAUNCH_PID" 2>/dev/null
    [ -n "$DRIVER_PID" ] && kill "$DRIVER_PID" 2>/dev/null
    # a booted simulator left behind keeps the CI job from finishing
    xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
}
trap cleanup EXIT

section "boot"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null

section "install"
xcrun simctl install "$UDID" "$APP" || exit 1
xcrun simctl install "$UDID" "$DRIVER_APP" || exit 1
DATA="$(xcrun simctl get_app_container "$UDID" "$BID" data)"
DRIVER_DATA="$(xcrun simctl get_app_container "$UDID" "$DRIVER_BID" data)"
LC_DEFAULTS="$DATA/Library/Preferences/$BID"
LOGS="$DATA/Documents/iCTRLRunner/Library/Logs/iCTRL"
echo "LiveContainer: $BID"
echo "data container: $DATA"
echo "driver: $DRIVER_BID (port $DRIVER_PORT)"
START="$(date -u '+%Y-%m-%d %H:%M:%S')"

section "driver: stand-alone iCTRL runner on :$DRIVER_PORT"
xcrun simctl spawn "$UDID" defaults write "$DRIVER_DATA/Library/Preferences/$DRIVER_BID" serverPort -int "$DRIVER_PORT"
SIMCTL_CHILD_ICTRL_ALLOW_AUTH_ONCE=1 xcrun simctl launch --console-pty "$UDID" "$DRIVER_BID" >"$OUT/driver-console.log" 2>&1 &
DRIVER_PID=$!
DRIVER=0
if wait_up "$DRIVER_PORT" 150 && drv pair --plain --name ci-driver; then
    DRIVER=1
    echo "driver ready"
else
    bad "the driver runner never came up, so the UI steps (3, 4) cannot run"
    tail -n 40 "$OUT/driver-console.log"
fi

# ── 1 ────────────────────────────────────────────────────────────────────────
section "1. LiveContainer starts the built-in runner"
# what LCAppModel.runApp leaves behind before it relaunches LiveContainer
xcrun simctl spawn "$UDID" defaults write "$LC_DEFAULTS" selected -string builtinICTRLRunner
xcrun simctl spawn "$UDID" defaults write "$LC_DEFAULTS" selectedContainer -string "$RUNNER_CONTAINER"
SIMCTL_CHILD_ICTRL_ALLOW_AUTH_ONCE=1 xcrun simctl launch --console-pty "$UDID" "$BID" >"$OUT/console.log" 2>&1 &
LAUNCH_PID=$!

runner_up=0
for _ in $(seq 1 75); do
    if up "$PORT" "$OUT/schema.json"; then
        runner_up=1
        break
    fi
    # simctl launch --console-pty returns when the app process ends
    if ! kill -0 "$LAUNCH_PID" 2>/dev/null; then
        echo "LiveContainer exited before the runner answered"
        break
    fi
    sleep 2
done

if [ "$runner_up" = 1 ]; then
    ok "the runner answers on :$PORT inside LiveContainer"
    python3 -c '
import json, sys
s = json.load(open(sys.argv[1]))
print("server_version:", s.get("server_version"), " protocol_version:", s.get("protocol_version"))
print("methods:", len(s.get("methods", s.get("rpc_methods", []))))
' "$OUT/schema.json" || head -c 400 "$OUT/schema.json"
    curl -s -m 3 "http://127.0.0.1:$PORT/whoami"; echo

    if rpc pair --plain --name ci-smoke-test; then
        ok "paired with the runner"
        rpc call device_info >"$OUT/device_info.json" 2>&1
        if rpc_ok "$OUT/device_info.json"; then
            ok "device_info"
            head -c 1200 "$OUT/device_info.json"; echo
        else
            bad "device_info"; tail -n 5 "$OUT/device_info.json"
        fi
        if rpc shot "$OUT/ictrl-screenshot.jpg"; then
            ok "screenshot through XCUITest ($(wc -c <"$OUT/ictrl-screenshot.jpg") bytes)"
        else
            bad "screenshot through XCUITest"
        fi
        rpc call page_source '{"visible_only":true,"max_children":20}' >"$OUT/page_source.json" 2>&1
        if rpc_ok "$OUT/page_source.json"; then
            ok "page_source ($(wc -c <"$OUT/page_source.json") bytes)"
        else
            bad "page_source"; tail -n 5 "$OUT/page_source.json"
        fi
    else
        bad "pairing with the runner"
    fi
else
    bad "the runner never answered on :$PORT"
fi

# ── 2 ────────────────────────────────────────────────────────────────────────
if [ "$runner_up" = 1 ]; then
    section "2. ictrl://start while the runner runs"
    # ictrl:// is LiveContainer's scheme; with the runner running, TweakLoader
    # hands it to the runner. This is what an agent on the phone (or the
    # runner waking itself) does. It also brings LiveContainer to the front.
    before="$(cat "$LOGS"/*.log 2>/dev/null | wc -l)"
    # proof of delivery, not the open_url request line itself
    DELIVERED="early-captured URL ictrl://start|ictrl://start with no callback|openURLContexts fired"
    rpc call open_url '{"url":"ictrl://start"}' >"$OUT/open_url.json" 2>&1
    rpc_ok "$OUT/open_url.json" || { echo "open_url replied:"; tail -n 3 "$OUT/open_url.json"; }
    new_lines=""
    for _ in $(seq 1 10); do
        sleep 2
        new_lines="$(cat "$LOGS"/*.log 2>/dev/null | tail -n +"$((before + 1))")"
        grep -q -E "$DELIVERED" <<<"$new_lines" && break
        # in case the system asks "Open in “LiveContainer”?" first
        rpc call find_and_tap '{"element_id":"Open","element_type":"button","bundle_id":"com.apple.springboard","settle":false}' >"$OUT/tap_open.json" 2>&1
        rpc_ok "$OUT/tap_open.json" && echo "(tapped Open on the system prompt)"
    done
    if grep -q -E "$DELIVERED" <<<"$new_lines"; then
        ok "ictrl://start reached the runner through LiveContainer"
        grep -E "$DELIVERED" <<<"$new_lines" | tail -n 3
    else
        bad "ictrl://start reached the runner"
    fi
    if up "$PORT"; then
        ok "runner still answering with LiveContainer in front"
    else
        bad "runner still answering with LiveContainer in front"
    fi
fi

# ── 3 ────────────────────────────────────────────────────────────────────────
if [ "$runner_up" = 1 ] && [ "$DRIVER" = 1 ]; then
    section "3. the runner page in LiveContainer"
    sleep 2
    answer_prompts
    lc_tree "$OUT/overlay-tree.json"
    if grep -q -F "iCTRL Runner is running" "$OUT/overlay-tree.json" && grep -q -F "Back to LiveContainer" "$OUT/overlay-tree.json"; then
        ok "LiveContainer shows the runner page (accessibility tree)"
    else
        bad "LiveContainer shows the runner page (accessibility tree)"
        head -c 3000 "$OUT/overlay-tree.json"; echo
    fi
    xcrun simctl io "$UDID" screenshot "$OUT/overlay.png" >/dev/null 2>&1 || true
    n="$(ocr_count "iCTRL Runner is running" "$OUT/overlay-ocr.json")"
    if [ "$n" != "?" ] && [ "$n" -gt 0 ]; then
        ok "the runner page is on screen (OCR)"
    else
        bad "the runner page is on screen (OCR: $n)"
        head -c 1500 "$OUT/overlay-ocr.json"; echo
    fi

    if lc_tap "Keep Running in Background" '"element_type":"button"'; then
        sleep 3
        if up "$PORT"; then ok "Keep Running in Background: runner still answering"; else bad "Keep Running in Background: runner still answering"; fi
        n="$(ocr_count "iCTRL Runner is running" "$OUT/background-ocr.json")"
        if [ "$n" = 0 ]; then
            ok "Keep Running in Background: LiveContainer went to the background"
        else
            bad "Keep Running in Background: LiveContainer went to the background (OCR: $n)"
            head -c 1500 "$OUT/background-ocr.json"; echo
        fi
    else
        bad "tap Keep Running in Background"
    fi

    # tapping LiveContainer's icon again
    drv call launch_app "{\"bundle_id\":\"$BID\"}" >"$OUT/launch_lc.json" 2>&1
    shown=0
    for _ in 1 2 3 4 5; do
        sleep 2
        answer_prompts
        lc_find "Back to LiveContainer" button && { shown=1; break; }
    done
    if [ "$shown" = 1 ]; then ok "reopening LiveContainer shows the runner page again"; else bad "reopening LiveContainer shows the runner page again"; fi

    if lc_tap "Back to LiveContainer" '"element_type":"button"'; then
        sleep 2
        # LiveContainer kills its own process right after this tap, so the
        # reply may not come back cleanly: judge by what happens next.
        lc_tap "Stop Runner" '"element_type":"button"' || note "no clean reply to the Stop Runner tap"
        if wait_down "$PORT" 30; then
            ok "Back to LiveContainer → Stop Runner: runner stopped"
            back=0
            for _ in $(seq 1 15); do
                sleep 2
                lc_find "iCTRL Runner" button && { back=1; break; }
            done
            if [ "$back" = 1 ]; then
                ok "Stop Runner relaunched LiveContainer into My Apps"
            elif ! lc_running; then
                # LiveContainer relaunches itself by asking LaunchServices to
                # open it and then killing its process; on a simulator the
                # reopen does not always happen. A user would tap the icon:
                # it has to open into My Apps, not into the runner again.
                note "LiveContainer closed but did not reopen by itself (its own relaunch; not reliable on a simulator), opening it"
                xcrun simctl launch "$UDID" "$BID" >/dev/null
                for _ in $(seq 1 20); do
                    sleep 2
                    lc_find "iCTRL Runner" button && { back=1; break; }
                done
                if [ "$back" = 1 ] && ! up "$PORT"; then
                    ok "Stop Runner returned to LiveContainer's My Apps (after opening it)"
                else
                    bad "Stop Runner returned to LiveContainer's My Apps"
                fi
            else
                bad "Stop Runner relaunched LiveContainer into My Apps"
                echo "(LiveContainer is running)"
            fi
        else
            bad "Back to LiveContainer → Stop Runner: runner stopped"
            lc_tree "$OUT/confirm-tree.json"; head -c 2000 "$OUT/confirm-tree.json"; echo
        fi
    else
        bad "tap Back to LiveContainer"
    fi
fi

# ── 4 ────────────────────────────────────────────────────────────────────────
if [ "$DRIVER" = 1 ]; then
    section "4. the iCTRL button in My Apps"
    [ -n "$LAUNCH_PID" ] && kill "$LAUNCH_PID" 2>/dev/null
    LAUNCH_PID=""
    if ! lc_find "iCTRL Runner" button; then
        note "LiveContainer's UI is not up (step 3 failed?), launching it"
        xcrun simctl terminate "$UDID" "$BID" >/dev/null 2>&1
        xcrun simctl spawn "$UDID" defaults delete "$LC_DEFAULTS" selected >/dev/null 2>&1
        xcrun simctl launch "$UDID" "$BID" >/dev/null
        for _ in $(seq 1 10); do sleep 2; lc_find "iCTRL Runner" button && break; done
    fi
    answer_prompts
    lc_dismiss_alerts
    lc_tree "$OUT/my-apps-tree.json"
    if lc_tap "iCTRL Runner" '"element_type":"button"'; then
        ok "the iCTRL button is in My Apps"
        sheet=0
        for _ in 1 2 3 4 5; do
            sleep 1
            lc_find "Start iCTRL Runner" && { sheet=1; break; }
        done
        lc_tree "$OUT/sheet-tree.json"
        if [ "$sheet" = 1 ]; then
            ok "the iCTRL button opens the runner sheet"
            grep -q -F "Not mounted" "$OUT/sheet-tree.json" && note "sheet: Developer Disk Image \"Not mounted\" (expected on a simulator, which has no DDI)"
            grep -q -F "Mounted\"" "$OUT/sheet-tree.json" && note "sheet: Developer Disk Image \"Mounted\""
            xcrun simctl io "$UDID" screenshot "$OUT/sheet.png" >/dev/null 2>&1 || true
            # A synthesized tap on a SwiftUI Form row can miss; fall back to
            # XCUIElement.tap() if the sheet is still there.
            lc_tap "Start iCTRL Runner" '"match":"contains"' || true
            sleep 3
            # LiveContainer asks for notifications itself before it switches
            # to the runner, if nobody has answered that yet
            answer_prompts
            if lc_find "Start iCTRL Runner"; then
                note "the sheet is still open, tapping again with XCUIElement.tap()"
                lc_tap "Start iCTRL Runner" '"match":"contains","fast":false' || true
                sleep 3
                answer_prompts
            fi
            started=0
            for _ in $(seq 1 50); do
                up "$PORT" && { started=1; break; }
                answer_prompts
                sleep 2
            done
            if [ "$started" = 1 ]; then
                ok "Start iCTRL Runner: LiveContainer relaunched into the runner"
                rpc call device_info >"$OUT/device_info_2.json" 2>&1
                if rpc_ok "$OUT/device_info_2.json"; then
                    ok "the key paired in step 1 still works (no re-pairing)"
                else
                    bad "the key paired in step 1 still works (no re-pairing)"; tail -n 5 "$OUT/device_info_2.json"
                fi
            else
                bad "Start iCTRL Runner: LiveContainer relaunched into the runner"
                echo "selected = $(lc_selected || echo '(none)')"
                lc_running && echo "(LiveContainer is running)" || echo "(LiveContainer is not running)"
                xcrun simctl spawn "$UDID" defaults read "$LC_DEFAULTS" error 2>/dev/null && echo "(error above is LiveContainer's last launch error)"
            fi
        else
            bad "the iCTRL button opens the runner sheet"
            head -c 2500 "$OUT/sheet-tree.json"; echo
        fi
    else
        bad "the iCTRL button is in My Apps"
        head -c 2500 "$OUT/my-apps-tree.json"; echo
    fi
fi

# ── signatures ──────────────────────────────────────────────────────────────
section "signatures in the runner bundle LiveContainer assembled"
# What dyld loads from the runner bundle LiveContainer assembled must still
# carry a valid signature. A device rejects an executable whose Info.plist
# changed after signing ("code signature invalid"); a simulator does not
# check, so codesign checks the files the kernel would see.
ASM="$DATA/Library/iCTRLRunner/iCTRLUITests-Runner.app"
if [ "$runner_up" = 1 ]; then
    target="$(readlink "$ASM/iCTRLUITests-Runner")"
    case "$target" in
        */Frameworks/iCTRLRunnerApp.framework/iCTRLUITests-Runner) ok "assembled runner: the executable is the installed, signed file" ;;
        *) bad "assembled runner: the executable is the installed, signed file (it is ${target:-a copy})" ;;
    esac
    TB_INSTALLED="$(xcrun simctl get_app_container "$UDID" "$BID")/Frameworks/iCTRLUITests.framework"
    if diff -r "$TB_INSTALLED" "$ASM/PlugIns/iCTRLUITests.xctest" >"$OUT/test-bundle.diff" 2>&1; then
        ok "assembled runner: the test bundle is an unchanged copy"
    else
        bad "assembled runner: the test bundle is an unchanged copy"; head -n 10 "$OUT/test-bundle.diff"
    fi
    STARTUP_LOG="$DATA/Documents/iCTRLRunner/Library/Logs/runner-startup.log"
    if grep -q "iCTRL server ready" "$STARTUP_LOG" 2>/dev/null; then
        ok "the runner's startup output is kept in Library/Logs/runner-startup.log"
    else
        bad "the runner's startup output is kept in Library/Logs/runner-startup.log"
        tail -n 20 "$STARTUP_LOG" 2>/dev/null
    fi
    cp "$STARTUP_LOG" "$OUT/" 2>/dev/null
    for f in "$ASM/iCTRLUITests-Runner" "$ASM/PlugIns/iCTRLUITests.xctest/iCTRLUITests"; do
        real="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$f")"
        if codesign --verify --verbose=1 "$real" >"$OUT/codesign.txt" 2>&1; then
            ok "signature valid where dyld loads it: ${f#"$ASM"/}"
        else
            bad "signature valid where dyld loads it: ${f#"$ASM"/}"; cat "$OUT/codesign.txt"
        fi
    done
fi

# ── logs ─────────────────────────────────────────────────────────────────────
section "LiveContainer state"
xcrun simctl spawn "$UDID" defaults read "$LC_DEFAULTS" 2>/dev/null | grep -E '^\s*(error|selected|selectedContainer)' || echo "(no error / selection in LiveContainer's defaults)"
ls -la "$DATA/Library/iCTRLRunner" 2>/dev/null || echo "(no assembled runner bundle)"
ls "$DATA/Library/iCTRLRunner/iCTRLUITests-Runner.app" "$DATA/Library/iCTRLRunner/iCTRLUITests-Runner.app/PlugIns" 2>/dev/null

section "runner log (Documents/iCTRLRunner/Library/Logs/iCTRL)"
for f in "$LOGS"/*.log; do
    [ -f "$f" ] || { echo "(none)"; break; }
    cp "$f" "$OUT/"
    tail -n 100 "$f"
done

xcrun simctl io "$UDID" screenshot "$OUT/simulator.png" >/dev/null 2>&1 || true
[ -n "$LAUNCH_PID" ] && kill "$LAUNCH_PID" 2>/dev/null
LAUNCH_PID=""

section "console (stdout/stderr of the first launch)"
tail -n 40 "$OUT/console.log"

section "system log: LiveContainer / testmanagerd"
xcrun simctl spawn "$UDID" log show --start "$START" --style compact \
    --predicate 'process == "LiveContainer" OR process == "testmanagerd" OR (eventMessage CONTAINS[c] "ictrl")' \
    >"$OUT/system.log" 2>&1 || true
grep -E -i 'LCBootstrap|\[LC\]|ictrl|error|fault|crash' "$OUT/system.log" \
    | grep -v -E 'kAXPidStatusChangedNotification|compose failure|com\.apple\.dt\.xctest|^\s' | tail -n 80

crashes="$(find ~/Library/Logs/DiagnosticReports -name 'LiveContainer*' -newer "$OUT/.start" 2>/dev/null)"
if [ -n "$crashes" ]; then
    section "crash reports"
    for c in $crashes; do cp "$c" "$OUT/"; head -n 80 "$c"; done
fi

section "summary"
# (macOS bash 3.2 + set -u: guard the expansion of a possibly empty array)
printf '%s\n' ${RESULTS[@]+"${RESULTS[@]}"}
failed="$(printf '%s\n' ${RESULTS[@]+"${RESULTS[@]}"} | grep -c '^❌')"
echo
if [ "$failed" = 0 ] && [ "$runner_up" = 1 ]; then
    echo "✅ all ${#RESULTS[@]} checks passed"
    exit 0
fi
echo "❌ $failed of ${#RESULTS[@]} checks failed"
exit 1

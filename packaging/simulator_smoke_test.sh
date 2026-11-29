#!/bin/bash
#
# Smoke test for the built-in iCTRL runner, on an iOS simulator.
#
#   packaging/simulator_smoke_test.sh <LiveContainer.app (simulator build, runner embedded)> <out-dir>
#
# Installs LiveContainer, selects the built-in runner the way the iCTRL button
# does (selected = builtinICTRLRunner) and launches LiveContainer. The runner
# then has to come up inside LiveContainer's process: GET /schema answers,
# a localhost pairing succeeds (ICTRL_ALLOW_AUTH_ONCE=1 approves it without a
# tap) and device_info / screenshot go through XCUITest.
#
# Everything worth reading is printed to stdout; logs and the screenshots are
# left in <out-dir>. Exits non-zero if the runner never answered.

set -uo pipefail

APP="$(cd "$1" && pwd)"
mkdir -p "$2"
OUT="$(cd "$2" && pwd)"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLIENT="$ROOT/iCTRL/Scripts/ictrl_rpc.py"
PORT=8200
BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Info.plist")"

section() { echo; echo "──── $* ────"; }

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
cleanup() {
    [ -n "$LAUNCH_PID" ] && kill "$LAUNCH_PID" 2>/dev/null
    # a booted simulator left behind keeps the CI job from finishing
    xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
}
trap cleanup EXIT

section "boot"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null

section "install $BID"
xcrun simctl install "$UDID" "$APP" || exit 1
DATA="$(xcrun simctl get_app_container "$UDID" "$BID" data)"
echo "data container: $DATA"

# what LCAppModel.runApp does before relaunching into the guest
xcrun simctl spawn "$UDID" defaults write "$DATA/Library/Preferences/$BID" selected -string builtinICTRLRunner
xcrun simctl spawn "$UDID" defaults write "$DATA/Library/Preferences/$BID" selectedContainer -string 5D0C7E2A-1C7A-4B1E-9C3A-1C7A0000C7A1

section "launch"
START="$(date -u '+%Y-%m-%d %H:%M:%S')"
SIMCTL_CHILD_ICTRL_ALLOW_AUTH_ONCE=1 xcrun simctl launch --console-pty "$UDID" "$BID" >"$OUT/console.log" 2>&1 &
LAUNCH_PID=$!

up=0
for _ in $(seq 1 75); do
    if curl -sf -m 3 "http://127.0.0.1:$PORT/schema" -o "$OUT/schema.json"; then
        up=1
        break
    fi
    # simctl launch --console-pty returns when the app process ends
    if ! kill -0 "$LAUNCH_PID" 2>/dev/null; then
        echo "LiveContainer exited before the runner answered"
        break
    fi
    sleep 2
done

result=1
if [ "$up" = 1 ]; then
    section "runner is up: GET /schema"
    python3 -c '
import json, sys
s = json.load(open(sys.argv[1]))
print("server_version:", s.get("server_version"), " protocol_version:", s.get("protocol_version"))
print("methods:", len(s.get("methods", s.get("rpc_methods", []))))
' "$OUT/schema.json" || head -c 400 "$OUT/schema.json"
    curl -s -m 3 "http://127.0.0.1:$PORT/whoami"; echo

    section "pair (plain, localhost) and drive it"
    export HOME="$OUT/client-home"
    mkdir -p "$HOME"
    if python3 "$CLIENT" --host "127.0.0.1:$PORT" pair --plain --name ci-smoke-test; then
        if python3 "$CLIENT" --host "127.0.0.1:$PORT" call device_info >"$OUT/device_info.json"; then
            echo "device_info:"; head -c 1500 "$OUT/device_info.json"; echo
            result=0
        else
            echo "❌ device_info failed"
        fi
        if python3 "$CLIENT" --host "127.0.0.1:$PORT" shot "$OUT/ictrl-screenshot.jpg"; then
            echo "✅ screenshot through XCUITest: $(wc -c <"$OUT/ictrl-screenshot.jpg") bytes"
        else
            echo "❌ screenshot failed"
            result=1
        fi
        python3 "$CLIENT" --host "127.0.0.1:$PORT" call page_source '{"visible_only":true,"max_children":20}' >"$OUT/page_source.json" 2>&1 \
            && echo "✅ page_source: $(wc -c <"$OUT/page_source.json") bytes" \
            || { echo "⚠️ page_source failed:"; tail -5 "$OUT/page_source.json"; }

        # ictrl:// is registered by LiveContainer; with the runner running,
        # TweakLoader has to hand it to the runner. Opening it also brings
        # LiveContainer to the front, which is when the runner overlay shows.
        section "ictrl://start while the runner runs"
        RUNNER_LOGS=("$DATA"/Documents/iCTRLRunner/Library/Logs/iCTRL/*.log)
        before="$(cat "${RUNNER_LOGS[@]}" 2>/dev/null | wc -l)"
        # proof of delivery, not the open_url request line itself
        DELIVERED="early-captured URL ictrl://start|ictrl://start with no callback|openURLContexts fired"
        rpc_ok() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if "result" in d and "error" not in d else 1)' "$1" 2>/dev/null; }
        # What an agent on the phone (or the runner waking itself) does: open
        # ictrl://start. It goes to the scheme LiveContainer registers.
        python3 "$CLIENT" --host "127.0.0.1:$PORT" call open_url '{"url":"ictrl://start"}' >"$OUT/open_url.json" 2>&1
        rpc_ok "$OUT/open_url.json" && echo "✅ open_url ictrl://start sent" || { echo "⚠️ open_url:"; tail -n 3 "$OUT/open_url.json"; }
        new_lines=""
        for _ in $(seq 1 10); do
            sleep 2
            new_lines="$(cat "$DATA"/Documents/iCTRLRunner/Library/Logs/iCTRL/*.log 2>/dev/null | tail -n +"$((before + 1))")"
            grep -q -E "$DELIVERED" <<<"$new_lines" && break
            # The system may ask "Open in “LiveContainer”?" first; the runner
            # answers that SpringBoard alert itself, through XCUITest.
            python3 "$CLIENT" --host "127.0.0.1:$PORT" call find_and_tap \
                '{"element_id":"Open","element_type":"button","bundle_id":"com.apple.springboard","settle":false}' >"$OUT/tap_open.json" 2>&1
            rpc_ok "$OUT/tap_open.json" && echo "✅ the runner tapped Open on the system prompt"
        done
        if grep -q -E "$DELIVERED" <<<"$new_lines"; then
            echo "✅ the runner received ictrl://start through LiveContainer:"
            grep -E "$DELIVERED" <<<"$new_lines" | tail -n 4
        else
            echo "❌ ictrl://start did not reach the runner"
            result=1
        fi
        if curl -sf -m 3 "http://127.0.0.1:$PORT/schema" -o /dev/null; then
            echo "✅ runner still answering with LiveContainer in front"
        else
            echo "❌ runner stopped answering after LiveContainer came to the front"
            result=1
        fi
        xcrun simctl io "$UDID" screenshot "$OUT/overlay.png" >/dev/null 2>&1 || true
        python3 "$CLIENT" --host "127.0.0.1:$PORT" call page_source '{"visible_only":true}' >"$OUT/page_source_front.json" 2>&1 || true
        if grep -q -E "iCTRL Runner is running|Back to LiveContainer|Keep Running in Background" "$OUT/page_source_front.json"; then
            echo "✅ runner overlay is on screen"
        else
            echo "ℹ️ runner overlay not found in page_source (see overlay.png)"
        fi
    else
        echo "❌ pairing failed"
    fi
else
    section "❌ the runner never answered on :$PORT"
fi

section "LiveContainer state"
xcrun simctl spawn "$UDID" defaults read "$DATA/Library/Preferences/$BID" 2>/dev/null | grep -E '^\s*(error|selected|selectedContainer)' || echo "(no error / selection left in LiveContainer's defaults)"
ls -la "$DATA/Library/iCTRLRunner" 2>/dev/null || echo "(no assembled runner bundle)"
ls "$DATA/Library/iCTRLRunner/iCTRLUITests-Runner.app" "$DATA/Library/iCTRLRunner/iCTRLUITests-Runner.app/PlugIns" 2>/dev/null

section "runner log (Documents/iCTRLRunner/Library/Logs/iCTRL)"
for f in "$DATA"/Documents/iCTRLRunner/Library/Logs/iCTRL/*.log; do
    [ -f "$f" ] || { echo "(none)"; break; }
    cp "$f" "$OUT/"
    tail -n 80 "$f"
done

xcrun simctl io "$UDID" screenshot "$OUT/simulator.png" >/dev/null 2>&1 || true
kill "$LAUNCH_PID" 2>/dev/null || true
LAUNCH_PID=""

section "console (stdout/stderr)"
tail -n 60 "$OUT/console.log"

section "system log: LiveContainer / testmanagerd"
xcrun simctl spawn "$UDID" log show --start "$START" --style compact \
    --predicate 'process == "LiveContainer" OR process == "testmanagerd" OR (eventMessage CONTAINS[c] "ictrl")' \
    >"$OUT/system.log" 2>&1 || true
grep -E -i 'LCBootstrap|\[LC\]|ictrl|XCT|testmanager|automation|error|fault|crash' "$OUT/system.log" \
    | grep -v -E 'kAXPidStatusChangedNotification|compose failure|^\s' | tail -n 120

crashes="$(find ~/Library/Logs/DiagnosticReports -name 'LiveContainer*' -newer "$OUT/console.log" 2>/dev/null)"
if [ -n "$crashes" ]; then
    section "crash reports"
    for c in $crashes; do cp "$c" "$OUT/"; head -n 80 "$c"; done
fi

echo
if [ "$result" = 0 ]; then
    echo "✅ the built-in iCTRL runner ran inside LiveContainer and answered JSON-RPC"
else
    echo "❌ smoke test failed"
fi
exit "$result"

#!/bin/bash
#
# The one change this build makes to iCTRL's source, applied before it is
# built (the iCTRL/ folder in the repository stays as upstream has it).
#
#   packaging/patch_ictrl.sh <iCTRL source dir>
#
# The runner asks for notification permission in setUp and waits for the
# answer before it starts its server, without a time limit. iOS only shows
# the question while the app is in front, and the runner puts itself in the
# background as soon as it launches, so a first start can wait for good with
# nothing on screen. Built into LiveContainer, which asks the same question
# before it starts the runner, the runner waits at most 10 seconds and starts
# its server either way; the question stays pending and is answered the next
# time LiveContainer is in front.

set -euo pipefail

SRC="$1/iCTRLUITests/iCTRLUITests.swift"
count="$(grep -c '^        semaphore.wait()$' "$SRC" || true)"
if [ "$count" != 1 ]; then
    echo "❌ expected exactly one 'semaphore.wait()' in $SRC (found $count); update packaging/patch_ictrl.sh for this iCTRL version" >&2
    exit 1
fi
sed -i '' 's/^        semaphore.wait()$/        _ = semaphore.wait(timeout: .now() + 10)/' "$SRC"
grep -n 'semaphore.wait(timeout: .now() + 10)' "$SRC"

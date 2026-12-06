#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/scripts"

source "$SOURCE/history.sh"

TEST=$(mktemp -d /tmp/rsm-history-edge.XXXXXX)
RUNTIME="$TEST/runtime"

trap 'rm -rf -- "$TEST"' EXIT

mkdir -p "$RUNTIME"

exec 9>"$RUNTIME/worker.lock"
flock -n 9

create_job() {
    jq -n \
        --arg id "$(cat /proc/sys/kernel/random/uuid)" \
        '{
            id: $id,
            action: "start",
            status: "completed",
            pid: 12345,
            started: 1000,
            finished: 1152,
            exit_code: 0
        }' > "$RUNTIME/operation.json"

    printf 'SUCCESS - Mock startup completed\n' \
        > "$RUNTIME/operation.log"
}

echo "=== Test 1 - Idempotent History Protection ==="

create_job

archive_power_operation "$RUNTIME"

BEFORE=$(sha256sum "$RUNTIME/last-power.json")

# Ensure a repeated archive would have a different timestamp.
sleep 2

archive_power_operation "$RUNTIME"

AFTER=$(sha256sum "$RUNTIME/last-power.json")

[[ "$BEFORE" == "$AFTER" ]]

echo "PASS - Existing archive unchanged"

echo
echo "=== Test 2 - Recovery After Log Truncation ==="

: > "$RUNTIME/operation.log"

archive_power_operation "$RUNTIME"

AFTER=$(sha256sum "$RUNTIME/last-power.json")

[[ "$BEFORE" == "$AFTER" ]]

jq -e '
    .duration_seconds == 152 and
    .log == "SUCCESS - Mock startup completed\n"
' "$RUNTIME/last-power.json" >/dev/null

echo "PASS - Original log preserved"

echo
echo "=== Test 3 - Invalid Archive Destination ==="

rm -f "$RUNTIME/last-power.json"
mkdir "$RUNTIME/last-power.json"

create_job

BEFORE=$(sha256sum \
    "$RUNTIME/operation.json" \
    "$RUNTIME/operation.log")

RC=0
archive_power_operation "$RUNTIME" 2>/dev/null || RC=$?

[[ "$RC" -ne 0 ]]

AFTER=$(sha256sum \
    "$RUNTIME/operation.json" \
    "$RUNTIME/operation.log")

[[ "$BEFORE" == "$AFTER" ]]

[[ -z "$(ls -A "$RUNTIME/last-power.json")" ]]

[[ -z "$(find "$RUNTIME" -maxdepth 1 \
    -name '.last-power.*' -print -quit)" ]]

echo "PASS - Invalid destination rejected"
echo "PASS - Runtime data preserved"
echo "PASS - Temporary archive cleaned up"

echo
echo "=== Test 4 - Missing Server ID ==="

rmdir "$RUNTIME/last-power.json"

create_job
archive_power_operation "$RUNTIME"

HISTORY_BEFORE=$(sha256sum "$RUNTIME/last-power.json")

jq '.action = "server_start" | del(.server_id)' \
    "$RUNTIME/operation.json" > "$RUNTIME/job.tmp"

mv "$RUNTIME/job.tmp" "$RUNTIME/operation.json"

RC=0
archive_power_operation "$RUNTIME" 2>/dev/null || RC=$?

[[ "$RC" -ne 0 ]]
[[ "$HISTORY_BEFORE" == "$(sha256sum "$RUNTIME/last-power.json")" ]]

echo "PASS - Missing server ID rejected"
echo "PASS - Existing history preserved"

echo
echo "=== Test 5 - Invalid Server ID ==="

jq '.server_id = "../invalid-server"' \
    "$RUNTIME/operation.json" > "$RUNTIME/job.tmp"

mv "$RUNTIME/job.tmp" "$RUNTIME/operation.json"

RC=0
archive_power_operation "$RUNTIME" 2>/dev/null || RC=$?

[[ "$RC" -ne 0 ]]
[[ "$HISTORY_BEFORE" == "$(sha256sum "$RUNTIME/last-power.json")" ]]

echo "PASS - Invalid server ID rejected"
echo "PASS - Existing history preserved"

echo
echo "=== Test Summary ==="
echo "Passed: 5"
echo "Failed: 0"
echo "Total:  5"

echo
echo "SUCCESS - All 5 history edge case tests passed"

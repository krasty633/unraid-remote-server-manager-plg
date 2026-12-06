#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/scripts"

TEST=$(mktemp -d /tmp/rsm-history.XXXXXX)
RUNTIME="$TEST/runtime"
REVISION=$(printf 'a%.0s' {1..64})

trap 'rm -rf -- "$TEST"' EXIT

mkdir -p "$RUNTIME" "$TEST/state"

echo "=== Prepare Isolated Test Environment ==="

cp "$SOURCE"/{launcher,worker,history}.sh "$TEST/"

sed -i \
    -e "s|^RUNTIME=.*|RUNTIME=\"$RUNTIME\"|" \
    -e "s|^STATE_DIR=.*|STATE_DIR=\"$TEST/state\"|" \
    -e 's|mountpoint -q /boot|mountpoint -q /|' \
    "$TEST/launcher.sh"

sed -i \
    -e "s|^RUNTIME=.*|RUNTIME=\"$RUNTIME\"|" \
    "$TEST/worker.sh"

cat > "$TEST/validate-revision.php" <<'PHP'
<?php
exit(0);
PHP

cat > "$TEST/start-profile.php" <<'PHP'
<?php
exit(0);
PHP

cat > "$TEST/server-start.sh" <<'MOCK'
#!/bin/bash
set -euo pipefail

DIR="$(dirname -- "$0")"

echo "Mock server start: $1"

printf '%s\n' "$1" >> "$DIR/mock-calls"

if [[ -f "$DIR/simulate-failure" ]]; then
    echo "ERROR - Simulated backend failure"
    exit 42
fi

echo "SUCCESS - Mock operation completed"
MOCK

chmod 755 "$TEST/"*.sh

echo "=== Verify Test Isolation ==="

for SCRIPT in launcher worker; do
    grep -Fxq "RUNTIME=\"$RUNTIME\"" "$TEST/$SCRIPT.sh"
    bash -n "$TEST/$SCRIPT.sh"
done

grep -Fxq "STATE_DIR=\"$TEST/state\"" "$TEST/launcher.sh"
grep -Fq 'mountpoint -q / ||' "$TEST/launcher.sh"
grep -Fq 'WORKER="$SCRIPT_DIR/worker.sh"' "$TEST/launcher.sh"
grep -Fq 'PROFILE="$SCRIPT_DIR/start-profile.php"' "$TEST/launcher.sh"
grep -Fq 'REVISION_VALIDATOR="$SCRIPT_DIR/validate-revision.php"' "$TEST/launcher.sh"
grep -Fq '/server-start.sh"' "$TEST/worker.sh"

if grep -En \
    '/boot|/mnt/cache|/mnt/remotes|/run/remote-server-manager|/usr/local/emhttp/plugins|/var/lock/unraid2-control.lock' \
    "$TEST/launcher.sh" \
    "$TEST/worker.sh" \
    "$TEST/history.sh"
then
    echo "FAIL - Production path detected"
    exit 1
fi

[[ ! -e "$TEST/providers" ]]

echo "PASS - History test environment isolated"

touch "$RUNTIME/power-enabled"

snapshot() {
    sha256sum \
        "$RUNTIME/operation.json" \
        "$RUNTIME/operation.log" \
        "$RUNTIME/last-power.json" \
        "$TEST/mock-calls"
}

run_job() {
    local SERVER="$1"
    local EXPECTED="$2"
    local JOB_ID

    JOB_ID=$(bash "$TEST/launcher.sh" \
        server_start "$SERVER" "$REVISION")

    flock -w 15 "$RUNTIME/worker.lock" true

    jq -e \
        --arg id "$JOB_ID" \
        --arg server "$SERVER" \
        --arg expected "$EXPECTED" \
        '.id == $id and
         .action == "server_start" and
         .server_id == $server and
         .status == $expected' \
        "$RUNTIME/operation.json" >/dev/null
}

echo
echo "=== Test 1 - Successful Server Start ==="

run_job test-server-a completed

jq -e '
    .job.action == "server_start" and
    .job.server_id == "test-server-a" and
    .job.status == "completed" and
    .job.exit_code == 0 and
    (.duration_seconds | type == "number") and
    (.log | contains("SUCCESS - Mock operation completed"))
' "$RUNTIME/last-power.json" >/dev/null

[[ "$(wc -l < "$TEST/mock-calls")" -eq 1 ]]

echo "PASS - Successful server start archived"

echo
echo "=== Test 2 - Legacy Operations Rejected ==="

BEFORE=$(snapshot)

for ACTION in status start stop; do
    RC=0
    bash "$TEST/launcher.sh" "$ACTION" \
        test-server-a "$REVISION" || RC=$?

    [[ "$RC" -eq 64 ]]
done

[[ "$BEFORE" == "$(snapshot)" ]]

echo "PASS - Legacy operations rejected"
echo "PASS - Runtime and history unchanged"

echo
echo "=== Test 3 - Multi-Server History ==="

run_job test-server-b completed

jq -e '
    .job.action == "server_start" and
    .job.server_id == "test-server-b" and
    .job.status == "completed" and
    .job.exit_code == 0
' "$RUNTIME/last-power.json" >/dev/null

[[ "$(wc -l < "$TEST/mock-calls")" -eq 2 ]]

echo "PASS - History updated for different server"

echo
echo "=== Test 4 - Failed Server Start ==="

touch "$TEST/simulate-failure"

run_job test-server-a failed

jq -e '
    .job.action == "server_start" and
    .job.server_id == "test-server-a" and
    .job.status == "failed" and
    .job.exit_code == 42 and
    (.log | contains("Simulated backend failure"))
' "$RUNTIME/last-power.json" >/dev/null

rm -f "$TEST/simulate-failure"

[[ "$(wc -l < "$TEST/mock-calls")" -eq 3 ]]

echo "PASS - Failed server start archived"

echo
echo "=== Test 5 - Interrupted Job Recovery ==="

INTERRUPTED_ID=$(cat /proc/sys/kernel/random/uuid)

jq -n \
    --arg id "$INTERRUPTED_ID" \
    --argjson started "$(date +%s)" \
    '{
        id: $id,
        action: "server_start",
        server_id: "test-server-a",
        status: "running",
        pid: null,
        started: $started,
        finished: null,
        exit_code: null
    }' > "$RUNTIME/operation.json"

echo "Simulated interrupted power operation" \
    > "$RUNTIME/operation.log"

# Prevent the next worker from overwriting recovered history.
mv "$TEST/worker.sh" "$TEST/worker.real.sh"

cat > "$TEST/worker.sh" <<'MOCK'
#!/bin/bash
exit 0
MOCK

chmod 755 "$TEST/worker.sh"

bash "$TEST/launcher.sh" \
    server_start test-server-b "$REVISION" >/dev/null

flock -w 15 "$RUNTIME/worker.lock" true

mv -f "$TEST/worker.real.sh" "$TEST/worker.sh"

jq -e --arg id "$INTERRUPTED_ID" '
    .job.id == $id and
    .job.action == "server_start" and
    .job.server_id == "test-server-a" and
    .job.status == "interrupted" and
    .job.exit_code == null and
    .duration_seconds == null and
    (.log | contains("Simulated interrupted power operation"))
' "$RUNTIME/last-power.json" >/dev/null

[[ "$(wc -l < "$TEST/mock-calls")" -eq 3 ]]

echo "PASS - Interrupted operation recovered by launcher"

echo
echo "=== Test 6 - Safety Switch Protection ==="

rm -f "$RUNTIME/power-enabled"

BEFORE=$(snapshot)

RC=0
bash "$TEST/launcher.sh" \
    server_start test-server-a "$REVISION" || RC=$?

[[ "$RC" -eq 77 ]]
[[ "$BEFORE" == "$(snapshot)" ]]

echo "PASS - Disabled power operation rejected"
echo "PASS - Runtime and history unchanged"

echo
echo "=== Test 7 - Archival Failure Protection ==="

touch "$RUNTIME/power-enabled"

printf 'invalid-json\n' > "$RUNTIME/operation.json"

BEFORE=$(snapshot)

RC=0
bash "$TEST/launcher.sh" \
    server_start test-server-a "$REVISION" \
    2>/dev/null || RC=$?

[[ "$RC" -eq 78 ]]
[[ "$BEFORE" == "$(snapshot)" ]]

echo "PASS - Job reservation blocked"
echo "PASS - Existing runtime data preserved"

echo
echo "=== Test 8 - History File Permissions ==="

[[ "$(stat -c '%a' "$RUNTIME/last-power.json")" == "600" ]]

echo "PASS - History permissions 600"

echo
echo "=== Test Summary ==="
echo "Passed: 8"
echo "Failed: 0"
echo "Total:  8"

echo
echo "SUCCESS - All 8 lifecycle tests passed"

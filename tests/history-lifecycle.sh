#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/scripts"

TEST=$(mktemp -d /tmp/rsm-lifecycle.XXXXXX)
RUNTIME="$TEST/runtime"

trap 'rm -rf -- "$TEST"' EXIT

mkdir -p "$RUNTIME"

echo "=== Prepare Isolated Test Environment ==="

cp "$SOURCE"/{launcher,worker,history}.sh "$TEST/"

sed -i \
    -e "s|^RUNTIME=.*|RUNTIME=\"$RUNTIME\"|" \
    -e "s|^WORKER=.*|WORKER=\"$TEST/worker.sh\"|" \
    -e "s|^VALIDATOR=.*|VALIDATOR=\"$TEST/mock-validator.php\"|" \
    -e "s|^POWER_ENABLE=.*|POWER_ENABLE=\"$RUNTIME/power-enabled\"|" \
    "$TEST/launcher.sh"

sed -i \
    -e "s|^RUNTIME=.*|RUNTIME=\"$RUNTIME\"|" \
    -e "s|^BACKEND=.*|BACKEND=\"$TEST/mock-backend.sh\"|" \
    "$TEST/worker.sh"

cat > "$TEST/mock-validator.php" <<'PHP'
<?php
exit(0);
PHP

cat > "$TEST/mock-backend.sh" <<'BASH'
#!/bin/bash

echo "Mock backend action: $1"

if [[ -f "$(dirname "$0")/simulate-failure" ]]; then
    echo "ERROR - Simulated backend failure"
    exit 42
fi

echo "SUCCESS - Mock operation completed"
BASH

touch "$RUNTIME/power-enabled"

echo "OK - Isolated environment prepared"

run_job() {
    local ACTION="$1"
    local EXPECTED="$2"
    local JOB_ID

    JOB_ID=$(bash "$TEST/launcher.sh" "$ACTION")

    # Wait until the background worker releases its lock.
    flock -w 15 "$RUNTIME/worker.lock" true

    jq -e \
        --arg id "$JOB_ID" \
        --arg action "$ACTION" \
        --arg expected "$EXPECTED" \
        '.id == $id and
         .action == $action and
         .status == $expected' \
        "$RUNTIME/operation.json" >/dev/null
}

echo
echo "=== Test 1 - Successful Shutdown ==="

run_job stop completed

jq -e '
    .job.action == "stop" and
    .job.status == "completed" and
    .job.exit_code == 0 and
    (.duration_seconds | type == "number") and
    (.log | contains("SUCCESS - Mock operation completed"))
' "$RUNTIME/last-power.json" >/dev/null

echo "PASS - Shutdown archived by worker"

echo
echo "=== Test 2 - Status Refresh Isolation ==="

run_job status completed

BEFORE=$(sha256sum "$RUNTIME/last-power.json")

for I in 1 2 3; do
    run_job status completed
done

AFTER=$(sha256sum "$RUNTIME/last-power.json")

[[ "$BEFORE" == "$AFTER" ]]

echo "PASS - Repeated status jobs preserve history"

echo
echo "=== Test 3 - Successful Startup ==="

run_job start completed

jq -e '
    .job.action == "start" and
    .job.status == "completed" and
    .job.exit_code == 0
' "$RUNTIME/last-power.json" >/dev/null

echo "PASS - Startup archived by worker"

echo
echo "=== Test 4 - Failed Power Operation ==="

touch "$TEST/simulate-failure"

run_job stop failed

jq -e '
    .job.action == "stop" and
    .job.status == "failed" and
    .job.exit_code == 42 and
    (.log | contains("Simulated backend failure"))
' "$RUNTIME/last-power.json" >/dev/null

rm -f "$TEST/simulate-failure"

echo "PASS - Failed operation archived"

echo
echo "=== Test 5 - Interrupted Job Recovery ==="

jq -n \
    --arg id "$(cat /proc/sys/kernel/random/uuid)" \
    --argjson started "$(date +%s)" \
    '{
        id: $id,
        action: "start",
        status: "running",
        pid: null,
        started: $started,
        finished: null,
        exit_code: null
    }' > "$RUNTIME/operation.json"

echo "Simulated interrupted power operation" \
    > "$RUNTIME/operation.log"

run_job status completed

jq -e '
    .job.action == "start" and
    .job.status == "interrupted" and
    .job.exit_code == null and
    .duration_seconds == null and
    (.log | contains("Simulated interrupted power operation"))
' "$RUNTIME/last-power.json" >/dev/null

echo "PASS - Interrupted operation recovered by launcher"

echo
echo "=== Test 6 - Safety Switch Protection ==="

rm -f "$RUNTIME/power-enabled"

BEFORE=$(sha256sum \
    "$RUNTIME/operation.json" \
    "$RUNTIME/operation.log" \
    "$RUNTIME/last-power.json")

RC=0
bash "$TEST/launcher.sh" start || RC=$?

[[ "$RC" -eq 77 ]]

AFTER=$(sha256sum \
    "$RUNTIME/operation.json" \
    "$RUNTIME/operation.log" \
    "$RUNTIME/last-power.json")

[[ "$BEFORE" == "$AFTER" ]]

echo "PASS - Disabled power operation rejected"
echo "PASS - Runtime and history unchanged"

echo
echo "=== Test 7 - Archival Failure Protection ==="

printf 'invalid-json\n' > "$RUNTIME/operation.json"

BEFORE=$(sha256sum \
    "$RUNTIME/operation.json" \
    "$RUNTIME/operation.log" \
    "$RUNTIME/last-power.json")

RC=0
bash "$TEST/launcher.sh" status 2>/dev/null || RC=$?

[[ "$RC" -eq 78 ]]

AFTER=$(sha256sum \
    "$RUNTIME/operation.json" \
    "$RUNTIME/operation.log" \
    "$RUNTIME/last-power.json")

[[ "$BEFORE" == "$AFTER" ]]

echo "PASS - Job reservation blocked"
echo "PASS - Existing runtime data preserved"

echo
echo "=== Test 8 - History File Permissions ==="

[[ "$(stat -c '%a' "$RUNTIME/last-power.json")" == "600" ]]

echo "PASS - History permissions 600"

echo
echo "=== Final History ==="

jq . "$RUNTIME/last-power.json"

echo
echo "SUCCESS - All 8 lifecycle tests passed"

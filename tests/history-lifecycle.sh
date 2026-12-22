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

cp "$SOURCE"/{launcher,worker,history,persist-history,preconditions}.sh "$TEST/"
cp "$SOURCE/validate-power-settings.php" "$TEST/"
cp "$SOURCE/../include/settings.php" "$TEST/"

sed -i \
    "s|/../include/settings.php|/settings.php|" \
    "$TEST/validate-power-settings.php"

sed -i \
    -e "s|/boot/config/plugins/remote.server.manager/settings.json|$TEST/settings.json|g" \
    -e "s|'/boot'|'/'|g" \
    "$TEST/settings.php"

sed -i \
    -e "s|^RUNTIME=.*|RUNTIME=\"$RUNTIME\"|" \
    -e "s|^STATE_DIR=.*|STATE_DIR=\"$TEST/state\"|" \
    -e 's|mountpoint -q /boot|mountpoint -q /|' \
    "$TEST/launcher.sh"

sed -i \
    -e "s|^RUNTIME=.*|RUNTIME=\"$RUNTIME\"|" \
    "$TEST/worker.sh"

sed -i \
    -e "s|^RSM_STATE_DIR=.*|RSM_STATE_DIR=\"$TEST/state\"|" \
    -e "s|^RSM_POWER_MARKER=.*|RSM_POWER_MARKER=\"$RUNTIME/power-enabled\"|" \
    -e 's|mountpoint -q /boot|mountpoint -q /|' \
    "$TEST/preconditions.sh"

sed -i \
    -e "s|^HISTORY_DIR=.*|HISTORY_DIR=\"$TEST/history\"|" \
    -e 's|mountpoint -q /boot|mountpoint -q /|' \
    "$TEST/persist-history.sh"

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

printf '%s\n' 'rsm_syslog() { return 0; }' > "$TEST/syslog.sh"

chmod 755 "$TEST/"*.sh

echo "=== Verify Test Isolation ==="

for SCRIPT in launcher worker; do
    grep -Fxq "RUNTIME=\"$RUNTIME\"" "$TEST/$SCRIPT.sh"
    bash -n "$TEST/$SCRIPT.sh"
done

grep -Fxq "RSM_STATE_DIR=\"$TEST/state\"" "$TEST/preconditions.sh"
grep -Fq 'mountpoint -q /; then' "$TEST/preconditions.sh"
grep -Fq 'WORKER="$SCRIPT_DIR/worker.sh"' "$TEST/launcher.sh"
grep -Fq 'PROFILE="$SCRIPT_DIR/start-profile.php"' "$TEST/launcher.sh"
grep -Fq 'REVISION_VALIDATOR="$SCRIPT_DIR/validate-revision.php"' "$TEST/launcher.sh"
grep -Fq '/server-start.sh"' "$TEST/worker.sh"

if grep -En \
    '/boot|/mnt/cache|/mnt/remotes|/run/remote-server-manager|/usr/local/emhttp/plugins|/var/lock/unraid2-control.lock' \
    "$TEST/launcher.sh" \
    "$TEST/worker.sh" \
    "$TEST/history.sh" \
    "$TEST/persist-history.sh" \
    "$TEST/preconditions.sh" \
    "$TEST/settings.php" \
    "$TEST/validate-power-settings.php"
then
    echo "FAIL - Production path detected"
    exit 1
fi

[[ ! -e "$TEST/providers" ]]

grep -Fq "$TEST/settings.json" "$TEST/settings.php"

grep -Fq "string \$mountpoint = '/'" \
    "$TEST/settings.php"

grep -Fxq "require_once __DIR__ . '/settings.php';" \
    "$TEST/validate-power-settings.php"

grep -Fq '"$RSM_PRECONDITIONS_DIR/validate-power-settings.php"' \
    "$TEST/preconditions.sh"
grep -Fq 'rsm_check_power || exit' "$TEST/launcher.sh"

php -d auto_prepend_file= -l "$TEST/settings.php"
php -d auto_prepend_file= -l "$TEST/validate-power-settings.php"

echo "PASS - History test environment isolated"

printf '%s\n' \
    '{"schema_version":1,"power_enabled":true}' \
    > "$TEST/settings.json"

php -d auto_prepend_file= \
    "$TEST/validate-power-settings.php"

echo "PASS - Isolated persistent settings enabled"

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
assert_settings_blocked() {
    local BEFORE
    local RC=0

    BEFORE=$(snapshot)

    bash "$TEST/launcher.sh" \
        server_start test-server-a "$REVISION" || RC=$?

    [[ "$RC" -eq 77 ]]
    [[ "$BEFORE" == "$(snapshot)" ]]
}

echo "=== Test 9 - Persistent Settings Disabled ==="

printf '%s\n' \
    '{"schema_version":1,"power_enabled":false}' \
    > "$TEST/settings.json"

assert_settings_blocked

echo "PASS - Disabled persistent settings block launcher"

echo
echo "=== Test 10 - Persistent Settings Missing ==="

rm -- "$TEST/settings.json"

assert_settings_blocked

echo "PASS - Missing persistent settings block launcher"

echo
echo "=== Test 11 - Invalid Persistent Settings ==="

printf '%s\n' '{invalid' > "$TEST/settings.json"

assert_settings_blocked

echo "PASS - Invalid persistent settings block launcher"

echo
echo "=== Test 12 - Persistent Settings Symlink ==="

printf '%s\n' \
    '{"schema_version":1,"power_enabled":true}' \
    > "$TEST/settings.json"

mv -- "$TEST/settings.json" "$TEST/settings-target.json"
ln -s "$TEST/settings-target.json" "$TEST/settings.json"

assert_settings_blocked

echo "PASS - Persistent settings symlink blocks launcher"

echo
echo "=== Test 13 - Persistent History ==="

# Tests 1, 3 and 4 ran real workers, test 5 recovered a job.
[[ "$(find "$TEST/history" -name '*.json' | wc -l)" -eq 4 ]]

jq -e '.job.status == "interrupted"' \
    "$TEST/history/"*"-$INTERRUPTED_ID.json" >/dev/null

echo "PASS - Completed, failed and interrupted starts saved"

echo
echo "=== Test 14 - Unusable History Never Blocks a Start ==="

rm -- "$TEST/settings.json"
mv -- "$TEST/settings-target.json" "$TEST/settings.json"
rm -f -- "$RUNTIME/operation.json"

rm -r -- "$TEST/history"
touch "$TEST/history"

run_job test-server-a completed
grep -Fq "Power history not saved to flash drive" "$RUNTIME/operation.log"

run_job test-server-b completed

echo "PASS - Starts work while history cannot be written"

LAST_ID=$(jq -r '.job.id' "$RUNTIME/last-power.json")
rm -- "$TEST/history"

run_job test-server-a completed
[[ -f "$(echo "$TEST/history/"*"-$LAST_ID.json")" ]]
[[ "$(find "$TEST/history" -name '*.json' | wc -l)" -eq 2 ]]

echo "PASS - Missed record is saved with the next start"

echo
echo "=== Test Summary ==="
echo "Passed: 14"
echo "Failed: 0"
echo "Total:  14"

echo
echo "SUCCESS - All 14 lifecycle tests passed"

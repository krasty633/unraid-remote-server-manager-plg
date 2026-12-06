#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/scripts"

TEST=$(mktemp -d /tmp/rsm-start-job.XXXXXX)
trap 'rm -rf -- "$TEST"' EXIT

export TEST

mkdir -p "$TEST/runtime" "$TEST/state"

RUNTIME="$TEST/runtime"
STATE="$RUNTIME/operation.json"
HISTORY="$RUNTIME/last-power.json"

for SCRIPT in launcher worker history; do
    sed \
        -e "s|/run/remote-server-manager|$RUNTIME|g" \
        -e "s|/boot/config/plugins/remote.server.manager/state|$TEST/state|g" \
        -e 's|mountpoint -q /boot|mountpoint -q /|' \
        "$SOURCE/$SCRIPT.sh" > "$TEST/$SCRIPT.sh"
done

# Isolated registry and real revision validator.

mkdir -p "$TEST/include"

cp "$SOURCE/../include/servers.php" "$TEST/include/servers.php"

sed -i \
    "s|/boot/config/plugins/remote.server.manager/servers.json|$TEST/servers.json|g" \
    "$TEST/include/servers.php"

grep -Fq "$TEST/servers.json" "$TEST/include/servers.php"

if grep -Fq '/boot/config/plugins/remote.server.manager/servers.json' \
    "$TEST/include/servers.php"; then
    exit 1
fi

sed "s|__DIR__ . '/../include/servers.php'|__DIR__ . '/include/servers.php'|" \
    "$SOURCE/validate-revision.php" > "$TEST/validate-revision.php"

printf '%s\n' '{"schema_version":1,"servers":[]}' > "$TEST/servers.json"

REVISION=$(sha256sum "$TEST/servers.json" | awk '{print $1}')
STALE=$(printf '%064d' 0)

/usr/bin/php -d auto_prepend_file= \
    "$TEST/validate-revision.php" "$REVISION"

cat > "$TEST/start-profile.php" <<'PHP'
<?php

if (($argv[1] ?? '') !== 'test-server') {
    exit(1);
}

echo '{"id":"test-server"}' . PHP_EOL;
PHP

cat > "$TEST/server-start.sh" <<'MOCK'
#!/bin/bash

set -euo pipefail

[[ "$1" == "test-server" ]] || exit 64

[[ "/proc/$$/fd/9" -ef "$TEST/runtime/worker.lock" ]] ||
    exit 75

flock -n 9 || exit 75

jq -e '
    .action == "server_start" and
    .server_id == "test-server" and
    .status == "running"
' "$TEST/runtime/operation.json" >/dev/null

echo "START - $1"

touch "$TEST/worker-running"

sleep 2

if [[ "${MOCK_START_FAIL:-0}" == 1 ]]; then
    echo "ERROR - Simulated start failure"
    exit 1
fi

echo "SUCCESS - Simulated server boot"
MOCK

echo "=== Isolation Validation ==="

grep -Fxq "STATE_DIR=\"$TEST/state\"" "$TEST/launcher.sh"

grep -Fxq "RUNTIME=\"$RUNTIME\"" "$TEST/launcher.sh"
grep -Fxq "RUNTIME=\"$RUNTIME\"" "$TEST/worker.sh"

if grep -En \
    '/mnt/cache|/mnt/remotes|/boot/config|/run/remote-server-manager|/var/lock/unraid2-control.lock|/usr/local/emhttp/plugins/remote.server.manager' \
    "$TEST/launcher.sh" \
    "$TEST/worker.sh" \
    "$TEST/history.sh" \
    "$TEST/include/servers.php"
then
    echo "FAIL - Production path detected"
    exit 1
fi

bash -n "$TEST/launcher.sh"
bash -n "$TEST/worker.sh"
bash -n "$TEST/history.sh"

echo "PASS - Isolated job environment verified"

chmod 755 "$TEST/"*.sh

touch "$RUNTIME/power-enabled"

launch() {
    bash "$TEST/launcher.sh" "$@"
}

wait_for_completion() {
    local ATTEMPT

    for ATTEMPT in {1..150}; do
        if (
            exec 7>"$RUNTIME/worker.lock"
            flock -n 7
        ); then
            return 0
        fi

        sleep 0.1
    done

    echo "FAIL - Worker completion timeout" >&2
    return 1
}

expect_exit() {
    local EXPECTED="$1"
    local RC=0

    shift

    launch "$@" >/dev/null 2>&1 || RC=$?

    if [[ "$RC" != "$EXPECTED" ]]; then
        echo "FAIL - Expected exit $EXPECTED, got $RC"
        exit 1
    fi
}

echo "=== Revision Safety Tests ==="

expect_exit 64 server_start test-server
echo "PASS - Missing revision rejected"

expect_exit 64 server_start test-server invalid
echo "PASS - Invalid revision rejected"

expect_exit 79 server_start test-server "$STALE"
echo "PASS - Stale revision rejected"

[[ ! -e "$STATE" ]]
[[ ! -e "$HISTORY" ]]
[[ ! -e "$TEST/worker-running" ]]
[[ ! -e "$RUNTIME/operation.log" ]]

echo "PASS - Rejected revision creates no job or history"

(
    exec 7>"$RUNTIME/worker.lock"
    flock -n 7

    expect_exit 75 server_start test-server "$STALE"
)

echo "PASS - Worker lock checked before revision"

mv "$TEST/servers.json" "$TEST/servers.offline"

expect_exit 69 server_start test-server "$REVISION"

mv "$TEST/servers.offline" "$TEST/servers.json"

echo "PASS - Missing registry rejected"

cp "$TEST/servers.json" "$TEST/servers.valid"

printf '%s\n' 'invalid JSON' > "$TEST/servers.json"

expect_exit 69 server_start test-server "$REVISION"

mv "$TEST/servers.valid" "$TEST/servers.json"

echo "PASS - Corrupted registry rejected"

[[ ! -e "$STATE" ]]
[[ ! -e "$TEST/worker-running" ]]

echo
echo "=== Existing Job Regression Tests ==="

JOB_ID=$(launch server_start test-server "$REVISION")

[[ "$JOB_ID" =~ ^[a-f0-9-]{36}$ ]]
echo "PASS 01 - Job reservation"

jq -e --arg id "$JOB_ID" '
    .id == $id and
    .action == "server_start" and
    .server_id == "test-server"
' "$STATE" >/dev/null

echo "PASS 02 - Server ID stored in job state"

expect_exit 75 server_start test-server "$REVISION"
echo "PASS 03 - Concurrent job rejected"

wait_for_completion

[[ -f "$TEST/worker-running" ]]
echo "PASS 04 - Running state and inherited lock verified"

jq -e --arg id "$JOB_ID" '
    .id == $id and
    .server_id == "test-server" and
    .status == "completed" and
    .exit_code == 0
' "$STATE" >/dev/null

echo "PASS 05 - Successful job completion"

jq -e --arg id "$JOB_ID" '
    .job.id == $id and
    .job.server_id == "test-server" and
    .job.status == "completed" and
    (.log | contains("SUCCESS - Simulated server boot"))
' "$HISTORY" >/dev/null

echo "PASS 06 - Successful power history archival"

cp "$HISTORY" "$TEST/history-before.json"
cp "$STATE" "$TEST/state-before.json"
cp "$RUNTIME/operation.log" "$TEST/log-before.txt"

rm -f "$TEST/worker-running"

expect_exit 79 server_start test-server "$STALE"

cmp "$HISTORY" "$TEST/history-before.json"
cmp "$STATE" "$TEST/state-before.json"
cmp "$RUNTIME/operation.log" "$TEST/log-before.txt"

[[ ! -e "$TEST/worker-running" ]]

echo "PASS - Stale revision preserves existing job and history"

expect_exit 64 status
expect_exit 64 start
expect_exit 64 stop

cmp "$HISTORY" "$TEST/history-before.json"
cmp "$STATE" "$TEST/state-before.json"
cmp "$RUNTIME/operation.log" "$TEST/log-before.txt"

[[ ! -e "$TEST/worker-running" ]]

echo "PASS 07 - Legacy operations rejected without state changes"

export MOCK_START_FAIL=1

FAILED_ID=$(launch server_start test-server "$REVISION")
wait_for_completion

jq -e --arg id "$FAILED_ID" '
    .id == $id and
    .server_id == "test-server" and
    .status == "failed" and
    .exit_code == 1
' "$STATE" >/dev/null

echo "PASS 08 - Failed job state"

jq -e --arg id "$FAILED_ID" '
    .job.id == $id and
    .job.server_id == "test-server" and
    .job.status == "failed" and
    (.log | contains("Simulated start failure"))
' "$HISTORY" >/dev/null

echo "PASS 09 - Failed power history archival"

unset MOCK_START_FAIL

rm "$RUNTIME/power-enabled"
expect_exit 77 server_start test-server "$REVISION"
touch "$RUNTIME/power-enabled"

echo "PASS 10 - Safety switch enforced"

expect_exit 76 server_start unknown-server "$REVISION"
echo "PASS 11 - Unknown server rejected"

expect_exit 64 server_start '../invalid' "$REVISION"
echo "PASS 12 - Invalid server ID rejected"

expect_exit 64 server_start "" "$REVISION"
echo "PASS 13 - Missing server ID rejected"

touch "$TEST/state/server-start.pending"
expect_exit 76 server_start test-server "$REVISION"
rm "$TEST/state/server-start.pending"

echo "PASS 14 - Global pending protection"

ln -s nonexistent "$TEST/state/server-start.pending"
expect_exit 76 server_start test-server "$REVISION"
rm "$TEST/state/server-start.pending"

echo "PASS 15 - Dangling pending marker rejected"

rmdir "$TEST/state"
expect_exit 69 server_start test-server "$REVISION"
mkdir "$TEST/state"

echo "PASS 16 - Missing persistent state rejected"

mv "$TEST/state" "$TEST/state.real"
ln -s "$TEST/state.real" "$TEST/state"

expect_exit 69 server_start test-server "$REVISION"

rm "$TEST/state"
mv "$TEST/state.real" "$TEST/state"

echo "PASS 17 - Symlinked state directory rejected"

rm "$RUNTIME/power-enabled"
ln -s nonexistent "$RUNTIME/power-enabled"

expect_exit 77 server_start test-server "$REVISION"

rm "$RUNTIME/power-enabled"
touch "$RUNTIME/power-enabled"

echo "PASS 18 - Dangling safety switch rejected"

echo
echo "SUCCESS - All 26 asynchronous start job tests passed"

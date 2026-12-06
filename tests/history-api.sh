#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/include"

TEST=$(mktemp -d /tmp/rsm-api.XXXXXX)
RUNTIME="$TEST/runtime"

trap 'rm -rf -- "$TEST"' EXIT

mkdir -p "$RUNTIME" "$TEST/state"

cp "$SOURCE/jobs.php" "$TEST/"

sed -i \
    "s|/run/remote-server-manager|$RUNTIME|g" \
    "$TEST/jobs.php"

sed -i \
    "s|/usr/local/emhttp/plugins/remote.server.manager/scripts/launcher.sh|$TEST/mock-launcher.sh|g" \
    "$TEST/jobs.php"

sed -i \
    -e "s|/boot/config/plugins/remote.server.manager/state|$TEST/state|g" \
    -e "s|'/boot'|'/'|g" \
    "$TEST/jobs.php"

echo "=== Verify Test Isolation ==="

grep -F "$RUNTIME" "$TEST/jobs.php"
grep -F "$TEST/mock-launcher.sh" "$TEST/jobs.php"
grep -F "$TEST/state" "$TEST/jobs.php"

if grep -En '/boot|/mnt/cache|/mnt/remotes|/run/remote-server-manager|/usr/local/emhttp/plugins' \
    "$TEST/jobs.php"; then
    echo "FAIL - Production path detected"
    exit 1
fi

echo "PASS - API test environment isolated"

cat > "$TEST/mock-launcher.sh" <<'BASH'
#!/bin/bash
exit 78
BASH

cat > "$TEST/api-test.php" <<'PHP'
<?php

declare(strict_types=1);

function respond(array $data, int $code = 200): never
{
    echo json_encode([
        'http_code' => $code,
        'response' => $data
    ], JSON_THROW_ON_ERROR);

    exit;
}

require __DIR__ . '/jobs.php';

if (($argv[1] ?? '') === 'start') {
    $_POST['operation'] = 'server_start';
    $_POST['server_id'] = 'test-server';
    $_POST['revision'] = str_repeat('a', 64);
    startJob();
}

jobStatus();
PHP

api_status() {
    php -d auto_prepend_file= -d display_errors=1 \
        -d error_reporting=-1 \
        "$TEST/api-test.php"
}

echo
echo "=== Test 1 - Empty History ==="

api_status | jq -e '
    .http_code == 200 and
    .response.ok == true and
    .response.job.status == "idle" and
    .response.last_power == null and
    .response.power_enabled == false
' >/dev/null

echo "PASS - Empty history handled correctly"

echo
echo "=== Test 2 - Valid Power History ==="

cat > "$RUNTIME/last-power.json" <<'JSON'
{
    "job": {
        "id": "test-power-job",
        "action": "start",
        "status": "completed",
        "started": 1000,
        "finished": 1152,
        "exit_code": 0
    },
    "duration_seconds": 152,
    "archived_at": 1152,
    "log": "SUCCESS - Mock startup completed\n"
}
JSON

api_status | jq -e '
    .response.last_power.job.action == "start" and
    .response.last_power.job.status == "completed" and
    .response.last_power.duration_seconds == 152 and
    .response.last_power.log ==
        "SUCCESS - Mock startup completed\n"
' >/dev/null

echo "PASS - Complete power history returned"

echo
echo "=== Test 3 - Safety Switch Enabled ==="

touch "$RUNTIME/power-enabled"

api_status | jq -e '
    .response.power_enabled == true
' >/dev/null

echo "PASS - Safety switch enabled"

echo
echo "=== Test 4 - Safety Switch Disabled ==="

rm -f "$RUNTIME/power-enabled"

api_status | jq -e '
    .response.power_enabled == false
' >/dev/null

echo "PASS - Safety switch disabled"

echo
echo "=== Test 5 - Corrupted History ==="

printf 'invalid-json\n' > "$RUNTIME/last-power.json"

api_status | jq -e '
    .http_code == 200 and
    .response.ok == true and
    .response.last_power == null
' >/dev/null

echo "PASS - Corrupted history handled safely"

echo
echo "=== Test 6 - Incomplete History ==="

printf '{"job":{}}\n' > "$RUNTIME/last-power.json"

api_status | jq -e '
    .response.last_power == null
' >/dev/null

echo "PASS - Incomplete history rejected"

echo
echo "=== Test 7 - Archival Failure Response ==="

php -d auto_prepend_file= -d display_errors=1 \
    -d error_reporting=-1 \
    "$TEST/api-test.php" start | jq -e '
        .http_code == 503 and
        .response.ok == false and
        .response.exit_code == 78 and
        (.response.error | contains("archival failed"))
    ' >/dev/null

echo "PASS - Exit code 78 mapped to HTTP 503"

echo
echo "=== Test 8 - Generic Server Start History ==="

cat > "$RUNTIME/last-power.json" <<'JSON'
{
    "job": {
        "id": "test-generic-job",
        "action": "server_start",
        "server_id": "test-server",
        "status": "completed",
        "started": 1000,
        "finished": 1152,
        "exit_code": 0
    },
    "duration_seconds": 152,
    "archived_at": 1152,
    "log": "SUCCESS - Mock startup completed\n"
}
JSON

api_status | jq -e '
    .http_code == 200 and
    .response.last_power.job.action == "server_start" and
    .response.last_power.job.server_id == "test-server" and
    .response.last_power.job.status == "completed" and
    .response.last_power.duration_seconds == 152
' >/dev/null

echo "PASS - Generic server history returned"

echo
echo "SUCCESS - All 8 API regression tests passed"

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
cp "$SOURCE/settings.php" "$TEST/"

sed -i \
    -e "s|/boot/config/plugins/remote.server.manager/settings.json|$TEST/settings.json|g" \
    -e "s|'/boot'|'/'|g" \
    "$TEST/settings.php"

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
    "$TEST/jobs.php" "$TEST/settings.php"; then
    echo "FAIL - Production path detected"
    exit 1
fi

grep -Fq "$TEST/settings.json" "$TEST/settings.php"
grep -Fq "string \$mountpoint = '/'" "$TEST/settings.php"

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

printf '%s\n' \
    '{"schema_version":1,"power_enabled":true}' \
    > "$TEST/settings.json"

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
assert_power_disabled() {
    api_status | jq -e '
        .http_code == 200 and
        .response.ok == true and
        .response.power_enabled == false
    ' >/dev/null
}

echo "=== Test 9 - Persistent Setting Disabled ==="

touch "$RUNTIME/power-enabled"

printf '%s\n' \
    '{"schema_version":1,"power_enabled":false}' \
    > "$TEST/settings.json"

assert_power_disabled
echo "PASS - Disabled persistent setting enforced"

echo
echo "=== Test 10 - Missing Persistent Settings ==="

rm -- "$TEST/settings.json"

assert_power_disabled
echo "PASS - Missing settings rejected"

echo
echo "=== Test 11 - Invalid Persistent Settings ==="

printf '%s\n' '{invalid' > "$TEST/settings.json"

assert_power_disabled
echo "PASS - Invalid settings rejected"

echo
echo "=== Test 12 - Dangling Runtime Symlink ==="

printf '%s\n' \
    '{"schema_version":1,"power_enabled":true}' \
    > "$TEST/settings.json"

rm -- "$RUNTIME/power-enabled"
ln -s nonexistent "$RUNTIME/power-enabled"

assert_power_disabled
echo "PASS - Dangling runtime symlink rejected"

echo
echo "=== Test 13 - Runtime Marker Directory ==="

rm -- "$RUNTIME/power-enabled"
mkdir "$RUNTIME/power-enabled"

assert_power_disabled
echo "PASS - Runtime marker directory rejected"

echo
echo "=== Test 14 - Persistent Settings Symlink ==="

rmdir "$RUNTIME/power-enabled"
touch "$RUNTIME/power-enabled"

mv -- "$TEST/settings.json" "$TEST/settings-target.json"
ln -s "$TEST/settings-target.json" "$TEST/settings.json"

assert_power_disabled
echo "PASS - Persistent settings symlink rejected"

echo
echo "=== Power State Matrix ==="

SETTINGS="$TEST/settings.json"
MARKER="$RUNTIME/power-enabled"

rm -f -- "$SETTINGS" "$MARKER"

PASSED=14

assert_power_state() {
    local PERSISTENT="$1"
    local RUNTIME_STATE="$2"
    local ENABLED="$3"

    api_status | jq -e \
        --arg persistent "$PERSISTENT" \
        --arg runtime "$RUNTIME_STATE" \
        --argjson enabled "$ENABLED" '
            .http_code == 200 and
            .response.ok == true and
            .response.power_persistent_state == $persistent and
            .response.power_runtime_state == $runtime and
            .response.power_enabled == $enabled
        ' >/dev/null

    PASSED=$((PASSED + 1))

    printf 'PASS %02d - Persistent=%s Runtime=%s Enabled=%s\n' \
        "$PASSED" "$PERSISTENT" "$RUNTIME_STATE" "$ENABLED"
}

for PERSISTENT in enabled disabled missing invalid unavailable; do

    rm -f -- "$SETTINGS"

    case "$PERSISTENT" in
        enabled)
            printf '{"schema_version":1,"power_enabled":true}\n' \
                > "$SETTINGS"
            ;;
        disabled)
            printf '{"schema_version":1,"power_enabled":false}\n' \
                > "$SETTINGS"
            ;;
        missing)
            ;;
        invalid)
            printf 'invalid-json\n' > "$SETTINGS"
            ;;
        unavailable)
            mkdir "$TEST/unmounted"

            cp "$TEST/settings.php" "$TEST/settings.available.php"

            sed -i \
                "s|string \\\$mountpoint = '/'|string \\\$mountpoint = '$TEST/unmounted'|g" \
                "$TEST/settings.php"

            [[ "$(grep -Fc "string \$mountpoint = '$TEST/unmounted'" \
                "$TEST/settings.php")" -eq 2 ]]

            if mountpoint -q "$TEST/unmounted"; then
                echo "FAIL - Unexpected mounted test directory"
                exit 1
            fi
            ;;
    esac

    for RUNTIME_STATE in present absent invalid; do

        rm -f -- "$MARKER"

        case "$RUNTIME_STATE" in
            present)
                touch "$MARKER"
                ;;
            absent)
                ;;
            invalid)
                ln -s nonexistent "$MARKER"
                ;;
        esac

        ENABLED=false

        if [[ "$PERSISTENT" == "enabled" &&
              "$RUNTIME_STATE" == "present" ]]; then
            ENABLED=true
        fi

        assert_power_state \
            "$PERSISTENT" \
            "$RUNTIME_STATE" \
            "$ENABLED"

    done

    if [[ "$PERSISTENT" == "unavailable" ]]; then
        mv "$TEST/settings.available.php" "$TEST/settings.php"
        rmdir "$TEST/unmounted"
    fi

done

echo
echo "=== Additional Filesystem Validation ==="

rm -f -- "$SETTINGS" "$MARKER"

touch "$MARKER"

mkdir "$SETTINGS"
assert_power_state invalid present false
rmdir "$SETTINGS"

ln -s nonexistent "$SETTINGS"
assert_power_state invalid present false
rm "$SETTINGS"

ln -s "$TEST/settings-target.json" "$SETTINGS"
assert_power_state invalid present false
rm "$SETTINGS"

printf '{"schema_version":1,"power_enabled":true}\n' \
    > "$SETTINGS"

rm "$MARKER"
mkdir "$MARKER"

assert_power_state enabled invalid false

rmdir "$MARKER"

echo
echo "=== Pending Operation State ==="

touch "$MARKER"
touch "$TEST/state/server-start.pending"

api_status | jq -e '
    .http_code == 200 and
    .response.ok == true and
    .response.power_enabled == true and
    .response.power_persistent_state == "enabled" and
    .response.power_runtime_state == "present" and
    .response.power_pending == true
' >/dev/null

PASSED=$((PASSED + 1))
printf 'PASS %02d - Pending state reported independently\n' "$PASSED"

rm "$TEST/state/server-start.pending"

flock -n "$RUNTIME/worker.lock" true

[[ "$PASSED" -eq 34 ]]

echo
echo "SUCCESS - All $PASSED API regression tests passed"

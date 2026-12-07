#!/bin/bash

set -euo pipefail
umask 077

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager"

TEST=$(mktemp -d /tmp/rsm-settings-api.XXXXXX)
trap 'rm -rf -- "$TEST"' EXIT

export TEST

mkdir -p \
    "$TEST/include" \
    "$TEST/runtime" \
    "$TEST/persistent/state" \
    "$TEST/bin"

cp -a "$SOURCE/include/." "$TEST/include/"

SETTINGS="$TEST/persistent/settings.json"
MARKER="$TEST/runtime/power-enabled"
PENDING="$TEST/persistent/state/server-start.pending"

cp "$REPO/tests/fixtures/servers.json" "$TEST/servers.json"
cp "$TEST/servers.json" "$TEST/servers.json.bak"

echo "=== Prepare Isolated Settings API ==="

sed -i \
    -e "s|/run/remote-server-manager|$TEST/runtime|g" \
    -e "s|/boot/config/plugins/remote.server.manager/state|$TEST/persistent/state|g" \
    -e "s|'/boot'|'/'|g" \
    -e "s|/usr/local/emhttp/plugins/remote.server.manager/scripts/launcher.sh|$TEST/disabled-launcher.sh|g" \
    "$TEST/include/jobs.php"

sed -i \
    -e "s|/boot/config/plugins/remote.server.manager/settings.json|$SETTINGS|g" \
    -e "s|'/boot'|'/'|g" \
    "$TEST/include/settings.php"

sed -i \
    "s|/boot/config/plugins/remote.server.manager/servers.json|$TEST/servers.json|g" \
    "$TEST/include/servers.php"

sed -i \
    "s|const RSM_BOOT_MOUNT = '/boot';|const RSM_BOOT_MOUNT = '/';|" \
    "$TEST/include/server-config-api.php"

# Inject a write failure immediately before atomic replacement.
# Only the isolated PHP copy is modified.

php -d auto_prepend_file= /dev/stdin \
    "$TEST/include/server-config-api.php" <<'PHP'
<?php

$path = $argv[1];
$source = file_get_contents($path);

$old = 'if (!rename($temporary, $path)) {';

$new = <<<'CODE'
if (getenv('MOCK_WRITE_FAIL') === '1') {
            throw new RuntimeException('Simulated atomic write failure');
        }

        if (!rename($temporary, $path)) {
CODE;

if (substr_count($source, $old) !== 1) {
    throw new RuntimeException('Unexpected atomic write implementation');
}

$source = str_replace($old, $new, $source);

if (file_put_contents($path, $source) !== strlen($source)) {
    throw new RuntimeException('Fault injection setup failed');
}
PHP

cat > "$TEST/bin/mountpoint" <<'MOCK'
#!/bin/bash

[[ "${1:-}" == "-q" ]] || exit 1
shift

if [[ "${1:-}" == "--" ]]; then
    shift
fi

[[ "$#" -eq 1 && "$1" == "/" ]] || exit 1
[[ "${MOCK_BOOT_FAIL:-0}" == 0 ]]
MOCK

cat > "$TEST/bin/sync" <<'MOCK'
#!/bin/bash

[[ "$#" -eq 3 ]]
[[ "$1" == "-f" ]]
[[ "$2" == "--" ]]
[[ "$3" == "$TEST/persistent" ]] || exit 1

echo "sync" >> "$TEST/sync-events"

[[ "${MOCK_SYNC_FAIL:-0}" == 0 ]]
MOCK

chmod 755 "$TEST/bin/"*
export PATH="$TEST/bin:$PATH"

echo "=== Isolation Validation ==="

grep -Fq "$TEST/runtime" "$TEST/include/jobs.php"
grep -Fq "$TEST/persistent/state" "$TEST/include/jobs.php"
grep -Fq "$SETTINGS" "$TEST/include/settings.php"
grep -Fq "$TEST/servers.json" "$TEST/include/servers.php"

grep -Fq "const RSM_BOOT_MOUNT = '/';" \
    "$TEST/include/server-config-api.php"

grep -Fq "string \$mountpoint = '/'" \
    "$TEST/include/settings.php"

if grep -En \
    '/boot/config|/mnt/cache|/mnt/remotes|/run/remote-server-manager|/usr/local/emhttp/plugins|/var/lock/unraid2-control.lock' \
    "$TEST/include/jobs.php" \
    "$TEST/include/settings.php" \
    "$TEST/include/settings-api.php" \
    "$TEST/include/servers.php" \
    "$TEST/include/server-config-api.php"
then
    echo "FAIL - Production path detected"
    exit 1
fi

[[ "$(command -v sync)" == "$TEST/bin/sync" ]]
[[ "$(command -v mountpoint)" == "$TEST/bin/mountpoint" ]]

for FILE in jobs settings settings-api servers server-config-api backend; do
    php -d auto_prepend_file= -l "$TEST/include/$FILE.php"
done

echo "PASS - Isolated settings environment verified"

cat > "$TEST/request.php" <<'PHP'
<?php

declare(strict_types=1);

$_POST = json_decode(
    $argv[1],
    true,
    512,
    JSON_THROW_ON_ERROR
);

$_SERVER['REQUEST_METHOD'] = $argv[2] ?? 'POST';

if (($argv[3] ?? 'validated') === 'validated') {
    function csrf_terminate(): never
    {
        exit(1);
    }
}

register_shutdown_function(function (): void {
    fwrite(
        STDERR,
        'HTTP_STATUS=' .
        (http_response_code() ?: 200) .
        PHP_EOL
    );
});

require __DIR__ . '/include/backend.php';
PHP

PASSED=0

ENABLE='{"action":"power_settings_save","power_enabled":"1"}'
DISABLE='{"action":"power_settings_save","power_enabled":"0"}'

request() {
    php -d auto_prepend_file= \
        -d display_errors=stderr \
        -d error_reporting=-1 \
        "$TEST/request.php" \
        "$1" "${2:-POST}" "${3:-validated}" \
        > "$TEST/response.json" \
        2> "$TEST/response.stderr"
}

check() {
    local NAME="$1"
    local HTTP="$2"
    local FILTER="$3"

    if ! grep -Fxq "HTTP_STATUS=$HTTP" "$TEST/response.stderr" ||
       ! jq -e "$FILTER" "$TEST/response.json" >/dev/null
    then
        echo "FAIL - $NAME"
        cat "$TEST/response.json"
        cat "$TEST/response.stderr"
        exit 1
    fi

    PASSED=$((PASSED + 1))
    printf 'PASS %02d - %s\n' "$PASSED" "$NAME"
}

assert_enabled() {
    [[ -f "$SETTINGS" && ! -L "$SETTINGS" ]]
    [[ -f "$MARKER" && ! -L "$MARKER" ]]

    jq -e '
        .schema_version == 1 and
        .power_enabled == true
    ' "$SETTINGS" >/dev/null

    [[ "$(stat -c '%a' "$SETTINGS")" == "600" ]]
    [[ "$(stat -c '%a' "$MARKER")" == "600" ]]
}

assert_disabled() {
    [[ -f "$SETTINGS" && ! -L "$SETTINGS" ]]
    [[ ! -e "$MARKER" && ! -L "$MARKER" ]]

    jq -e '
        .schema_version == 1 and
        .power_enabled == false
    ' "$SETTINGS" >/dev/null

    [[ "$(stat -c '%a' "$SETTINGS")" == "600" ]]
}

assert_locks_released() {
    flock -n "$TEST/runtime/worker.lock" true
    flock -n "$TEST/runtime/management.lock" true
}

assert_no_temporary_files() {
    [[ -z "$(find "$TEST/persistent" \
        -maxdepth 1 -name '.registry-*' -print)" ]]
}

REGISTRY_HASH=$(sha256sum \
    "$TEST/servers.json" \
    "$TEST/servers.json.bak")

echo
echo "=== Settings Persistence ==="

request "$ENABLE"
assert_enabled
check "Enable power management" 200 \
    '.ok == true and .power_enabled == true and .persistent == true'

request "$ENABLE"
assert_enabled
check "Repeated enable" 200 \
    '.ok == true and .power_enabled == true and .persistent == true'

request "$DISABLE"
assert_disabled
check "Disable power management" 200 \
    '.ok == true and .power_enabled == false and .persistent == true'

request "$DISABLE"
assert_disabled
check "Repeated disable" 200 \
    '.ok == true and .power_enabled == false and .persistent == true'

[[ "$(grep -c '^sync$' "$TEST/sync-events")" -eq 4 ]]

echo
echo "=== HTTP Request Validation ==="

BEFORE=$(sha256sum "$SETTINGS")

request "$ENABLE" GET
check "GET rejected" 405 '.ok == false'

request "$ENABLE" POST unvalidated
check "Missing request validation" 503 '.ok == false'

for VALUE in 'null' 'true' 'false' '1' '0' '"true"' '"invalid"' '[]'; do
    PAYLOAD=$(jq -nc \
        --argjson value "$VALUE" \
        '{action:"power_settings_save",power_enabled:$value}')

    request "$PAYLOAD"
    check "Invalid payload: $VALUE" 400 '.ok == false'
done

request '{"action":"power_settings_save"}'
check "Missing power setting rejected" 400 '.ok == false'

[[ "$(sha256sum "$SETTINGS")" == "$BEFORE" ]]
assert_disabled

echo
echo "=== Locking and Pending Protection ==="

(
    exec 7>"$TEST/runtime/worker.lock"
    flock -n 7

    request "$ENABLE"

    check "Worker lock occupied" 409 \
        '.ok == false and .error == "Operation in progress"'
)

PASSED=$((PASSED + 1))

(
    exec 7>"$TEST/runtime/management.lock"
    flock -n 7

    request "$ENABLE"

    check "Management lock occupied" 409 \
        '.ok == false and .error == "KVM operation in progress"'
)

PASSED=$((PASSED + 1))

touch "$PENDING"

request "$ENABLE"
check "Pending operation blocks settings update" 409 '.ok == false'

rm "$PENDING"

ln -s nonexistent "$PENDING"

request "$ENABLE"
check "Dangling pending marker blocks update" 409 '.ok == false'

rm "$PENDING"

MOCK_BOOT_FAIL=1 request "$ENABLE"
check "Boot storage unavailable" 409 '.ok == false'

[[ "$(sha256sum "$SETTINGS")" == "$BEFORE" ]]
assert_disabled
assert_locks_released

echo
echo "=== Invalid Filesystem Objects ==="

mv "$SETTINGS" "$TEST/settings-target.json"
ln -s "$TEST/settings-target.json" "$SETTINGS"

TARGET_HASH=$(sha256sum "$TEST/settings-target.json")

request "$ENABLE"

[[ -L "$SETTINGS" ]]
[[ "$(sha256sum "$TEST/settings-target.json")" == "$TARGET_HASH" ]]
[[ ! -e "$MARKER" && ! -L "$MARKER" ]]

check "Settings symlink rejected without target modification" \
    503 '.ok == false'

rm "$SETTINGS"
mv "$TEST/settings-target.json" "$SETTINGS"

mv "$SETTINGS" "$TEST/settings-valid.json"
mkdir "$SETTINGS"

request "$ENABLE"

[[ -d "$SETTINGS" ]]
[[ ! -e "$MARKER" && ! -L "$MARKER" ]]

check "Settings directory rejected" 503 '.ok == false'

rmdir "$SETTINGS"
mv "$TEST/settings-valid.json" "$SETTINGS"

ln -s nonexistent "$MARKER"

request "$ENABLE"
assert_enabled

check "Dangling runtime marker replaced safely" 200 \
    '.ok == true and .power_enabled == true'

echo
echo "=== Atomic Write Failure ==="

BEFORE=$(sha256sum "$SETTINGS")

MOCK_WRITE_FAIL=1 request "$DISABLE"

[[ ! -e "$MARKER" && ! -L "$MARKER" ]]
[[ "$(sha256sum "$SETTINGS")" == "$BEFORE" ]]

assert_no_temporary_files
assert_locks_released

check "Failed atomic write removes runtime marker" 503 \
    '.ok == false'

jq -e '.power_enabled == true' "$SETTINGS" >/dev/null

echo "OBSERVED - Previous persistent enable setting remains"
echo "OBSERVED - Reboot may restore power management"

request "$DISABLE"
assert_disabled

check "Recovery after atomic write failure" 200 \
    '.ok == true and .power_enabled == false'

echo
echo "=== Storage Sync Failure ==="

MOCK_SYNC_FAIL=1 request "$ENABLE"

[[ ! -e "$MARKER" && ! -L "$MARKER" ]]

jq -e '.power_enabled == true' "$SETTINGS" >/dev/null

assert_no_temporary_files
assert_locks_released

check "Failed enable sync leaves runtime disabled" 503 \
    '.ok == false'

request "$ENABLE"
assert_enabled

check "Recovery after enable sync failure" 200 \
    '.ok == true and .power_enabled == true'

MOCK_SYNC_FAIL=1 request "$DISABLE"

[[ ! -e "$MARKER" && ! -L "$MARKER" ]]

jq -e '.power_enabled == false' "$SETTINGS" >/dev/null

assert_no_temporary_files
assert_locks_released

check "Failed disable sync leaves runtime disabled" 503 \
    '.ok == false'

request "$DISABLE"
assert_disabled

check "Recovery after disable sync failure" 200 \
    '.ok == true and .power_enabled == false'

echo
echo "=== Final Integrity Validation ==="

[[ "$(sha256sum \
    "$TEST/servers.json" \
    "$TEST/servers.json.bak")" == "$REGISTRY_HASH" ]]

assert_locks_released
assert_no_temporary_files

PASSED=$((PASSED + 1))
printf 'PASS %02d - Registry and backup preserved\n' "$PASSED"

PASSED=$((PASSED + 1))
printf 'PASS %02d - Locks released and no temporary files\n' "$PASSED"

echo
echo "SUCCESS - All $PASSED persistent settings API tests passed"

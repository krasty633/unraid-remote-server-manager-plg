#!/bin/bash
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$ROOT/source/usr/local/emhttp/plugins/remote.server.manager/include"

TEST="$(mktemp -d /tmp/rsm-config-safety.XXXXXX)"
trap 'rm -rf -- "$TEST"' EXIT

mkdir -p "$TEST/runtime" "$TEST/state"
cp -a "$SOURCE" "$TEST/include"

# Simulate local IPv4 addresses in the isolated copy.
cat > "$TEST/include/local-network.php" <<'PHP'
<?php

declare(strict_types=1);

function getLocalIPv4Addresses(): array
{
    return ['192.0.2.100'];
}
PHP

# Use the real root mountpoint as an available test mount.
# No mount or unmount operations are performed.
sed -i \
    "s|const RSM_BOOT_MOUNT = '/boot';|const RSM_BOOT_MOUNT = '/';|" \
    "$TEST/include/server-config-api.php"

grep -Fq "const RSM_BOOT_MOUNT = '/';" \
    "$TEST/include/server-config-api.php"

# Isolate all relevant production paths.
sed -i \
    -e "s|/run/remote-server-manager|$TEST/runtime|g" \
    -e "s|/boot/config/plugins/remote.server.manager/state|$TEST/state|g" \
    -e "s|'/boot'|'/'|g" \
    -e "s|/usr/local/emhttp/plugins/remote.server.manager/scripts/launcher.sh|$TEST/disabled-launcher.sh|g" \
    "$TEST/include/jobs.php"


sed -i \
    "s|/boot/config/plugins/remote.server.manager/servers.json|$TEST/servers.json|g" \
    "$TEST/include/servers.php"

# Isolate persistent power settings.
sed -i \
    -e "s|/boot/config/plugins/remote.server.manager/settings.json|$TEST/settings.json|g" \
    -e "s|'/boot'|'/'|g" \
    "$TEST/include/settings.php"

grep -Fq "$TEST/settings.json" \
    "$TEST/include/settings.php"

grep -Fq "string \$mountpoint = '/'" \
    "$TEST/include/settings.php"

# Verify isolation before executing PHP.
grep -Fq "$TEST/runtime" "$TEST/include/jobs.php"
grep -Fq "$TEST/state" "$TEST/include/jobs.php"
grep -Fq "RSM_RUNTIME . '/management.lock'" \
    "$TEST/include/server-config-api.php"

grep -Fq "$TEST/disabled-launcher.sh" \
    "$TEST/include/jobs.php"

grep -Fq "string \$mountpoint = '/'" \
    "$TEST/include/jobs.php"
grep -Fq "$TEST/servers.json" "$TEST/include/servers.php"

if grep -Eq \
    '/run/remote-server-manager|/mnt/cache|/var/lock/unraid2-control.lock|/boot/config|/usr/local/emhttp/plugins/remote.server.manager' \
    "$TEST/include/jobs.php" \
    "$TEST/include/server-config-api.php" \
    "$TEST/include/servers.php" \
    "$TEST/include/settings.php" \
    "$TEST/include/settings-api.php"
then
    echo "FAIL - Production path detected"
    exit 1
fi

cat > "$TEST/servers.json" <<'JSON'
{
    "schema_version": 1,
    "servers": []
}
JSON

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

if (($argv[3] ?? 'enabled') === 'enabled') {
    function csrf_terminate(): void
    {
        exit;
    }
}

ob_start();

register_shutdown_function(function (): void {
    $body = ob_get_clean();

    echo json_encode([
        'http_status' => http_response_code() ?: 200,
        'response' => json_decode(
            $body,
            true,
            512,
            JSON_THROW_ON_ERROR
        )
    ], JSON_THROW_ON_ERROR);
});

require __DIR__ . '/include/backend.php';
PHP

request() {
    php -d auto_prepend_file= "$TEST/request.php" "$@"
}

PASSED=0

check() {
    local NAME="$1"
    local RESPONSE="$2"
    local EXPECTED="$3"

    if ! jq -e \
        --argjson code "$EXPECTED" \
        '.http_status == $code and
         .response.ok == ($code == 200)' \
        <<< "$RESPONSE" >/dev/null
    then
        echo "FAIL - $NAME"
        echo "$RESPONSE"
        exit 1
    fi

    PASSED=$((PASSED + 1))
    echo "PASS - $NAME"
}

GET='{"action":"server_config_get"}'

RESPONSE=$(request "$GET")
check "Read configuration" "$RESPONSE" 200

REVISION=$(jq -er '.response.revision' <<< "$RESPONSE")

CONFIG=$(jq -nc '{
    schema_version: 1,
    servers: [{
        id: "test-server",
        name: "Test Server",
        management_ip: "192.0.2.10",
        webgui_url: "https://192.0.2.10",
        os: "unraid",
        enabled: true,
        local_host: false,
        power_management: true,
        kvm: {
            provider: "glinet-kvm",
            port: 0,
            port_id: "1.1"
        },
        timeouts: {
            boot: 300,
            shutdown: 300,
            poll_interval: 5
        }
    }]
}')

SAVE=$(jq -nc \
    --arg revision "$REVISION" \
    --arg config "$CONFIG" \
    '{
        action: "server_config_save",
        revision: $revision,
        config: $config
    }')

ORIGINAL=$(sha256sum "$TEST/servers.json")

echo
echo "=== First Setup Without Registry ==="

mv -- "$TEST/servers.json" "$TEST/servers.first"

RESPONSE=$(request '{"action":"server_list"}')
check "Missing registry listed as empty" "$RESPONSE" 200
jq -e '.response.count == 0' <<< "$RESPONSE" >/dev/null

RESPONSE=$(request "$GET")
check "Missing registry readable" "$RESPONSE" 200
jq -e '.response.config.servers == []' <<< "$RESPONSE" >/dev/null
[[ ! -e "$TEST/servers.json" ]]

FIRST=$(jq -c \
    --arg revision "$(jq -r '.response.revision' <<< "$RESPONSE")" \
    '.revision = $revision' <<< "$SAVE")

check "First configuration saved" "$(request "$FIRST")" 200
jq -e '.servers[0].id == "test-server"' "$TEST/servers.json" >/dev/null
[[ ! -e "$TEST/servers.json.bak" ]]

check "Second first-time save rejected as conflict" \
    "$(request "$FIRST")" 409

rm -- "$TEST/servers.json"
ln -s "$TEST/missing" "$TEST/servers.json"
check "Dangling registry link is not a first setup" "$(request "$GET")" 503
rm -- "$TEST/servers.json"

mv -- "$TEST/servers.first" "$TEST/servers.json"

echo
echo "=== HTTP Request Validation ==="

check "GET configuration request rejected" \
    "$(request "$GET" GET)" 405

check "GET save request rejected" \
    "$(request "$SAVE" GET)" 405

check "Missing request validation on read" \
    "$(request "$GET" POST disabled)" 503

check "Missing request validation on save" \
    "$(request "$SAVE" POST disabled)" 503

check "Unknown action rejected" \
    "$(request '{"action":"invalid_action"}')" 400

echo
echo "=== Administrative Safety Decoupling ==="

cp -- "$TEST/servers.json" "$TEST/servers.original"

printf '%s\n' \
    '{"schema_version":1,"power_enabled":true}' \
    > "$TEST/settings.json"

SETTINGS_HASH=$(sha256sum "$TEST/settings.json")

touch "$TEST/runtime/power-enabled"

RESPONSE=$(request '{"action":"job_status"}')

jq -e '
    .http_status == 200 and
    .response.power_enabled == true
' <<< "$RESPONSE" >/dev/null

echo "PASS - Effective power management enabled"
PASSED=$((PASSED + 1))

RESPONSE=$(request "$SAVE")

check "Configuration save with power management enabled" \
    "$RESPONSE" 200

jq -e '.response.changed == true' \
    <<< "$RESPONSE" >/dev/null

jq -e '.servers[0].id == "test-server"' \
    "$TEST/servers.json" >/dev/null

[[ -f "$TEST/runtime/power-enabled" ]]
[[ ! -L "$TEST/runtime/power-enabled" ]]
[[ "$(sha256sum "$TEST/settings.json")" == "$SETTINGS_HASH" ]]

echo "PASS - Power settings preserved during configuration save"
PASSED=$((PASSED + 1))

# Restore the original isolated registry and revision.
cp -- "$TEST/servers.original" "$TEST/servers.json"
rm -- "$TEST/servers.json.bak"

[[ "$(sha256sum "$TEST/servers.json")" == "$ORIGINAL" ]]

rm -- "$TEST/runtime/power-enabled"
ln -s nonexistent "$TEST/runtime/power-enabled"

RESPONSE=$(request '{"action":"job_status"}')

jq -e '
    .http_status == 200 and
    .response.power_enabled == false
' <<< "$RESPONSE" >/dev/null

echo "PASS - Invalid runtime marker disables power management"
PASSED=$((PASSED + 1))

RESPONSE=$(request "$SAVE")

check "Configuration save with dangling runtime marker" \
    "$RESPONSE" 200

jq -e '.response.changed == true' \
    <<< "$RESPONSE" >/dev/null

[[ -L "$TEST/runtime/power-enabled" ]]
[[ "$(sha256sum "$TEST/settings.json")" == "$SETTINGS_HASH" ]]

echo "PASS - Invalid runtime marker and settings preserved"
PASSED=$((PASSED + 1))

# Reset isolated fixtures for the remaining regression tests.
cp -- "$TEST/servers.original" "$TEST/servers.json"

rm -- "$TEST/servers.json.bak"
rm -- "$TEST/runtime/power-enabled"
rm -- "$TEST/settings.json"
rm -- "$TEST/servers.original"

[[ "$(sha256sum "$TEST/servers.json")" == "$ORIGINAL" ]]
[[ ! -e "$TEST/servers.json.bak" ]]

echo "PASS - Original test fixtures restored"

echo
echo "=== Pending Operations ==="

touch "$TEST/state/server-start.pending"

check "Pending operation blocks configuration" \
    "$(request "$SAVE")" 409

rm "$TEST/state/server-start.pending"

mkdir "$TEST/state/server-start.pending"

check "Directory pending marker blocks configuration" \
    "$(request "$SAVE")" 409

rmdir "$TEST/state/server-start.pending"

mv "$TEST/state" "$TEST/state.real"
ln -s "$TEST/state.real" "$TEST/state"

check "Symlinked state directory blocks configuration" \
    "$(request "$SAVE")" 409

rm "$TEST/state"
mv "$TEST/state.real" "$TEST/state"

ln -s "$TEST/missing" "$TEST/state/server-start.pending"

check "Dangling pending marker" \
    "$(request "$SAVE")" 409

rm "$TEST/state/server-start.pending"

echo
echo "=== Locking ==="

(
    exec 8>"$TEST/runtime/worker.lock"
    flock -n 8

    check "Worker lock occupied" \
        "$(request "$SAVE")" 409
)

PASSED=$((PASSED + 1))

(
    exec 9>"$TEST/runtime/management.lock"
    flock -n 9

    check "Management lock occupied" \
        "$(request "$SAVE")" 409
)

PASSED=$((PASSED + 1))

echo
echo "=== Storage Availability ==="

mv "$TEST/state" "$TEST/state.offline"

check "Pending storage unavailable" \
    "$(request "$SAVE")" 409

mv "$TEST/state.offline" "$TEST/state"

# Simulate unavailable Boot Storage using a non-mountpoint.
mkdir "$TEST/boot"

sed -i \
    "s|const RSM_BOOT_MOUNT = '/';|const RSM_BOOT_MOUNT = '$TEST/boot';|" \
    "$TEST/include/server-config-api.php"

RESPONSE=$(request "$SAVE")

check "Boot storage unavailable" "$RESPONSE" 409

jq -e '.response.error == "Boot storage unavailable"' \
    <<< "$RESPONSE" >/dev/null

sed -i \
    "s|const RSM_BOOT_MOUNT = '$TEST/boot';|const RSM_BOOT_MOUNT = '/';|" \
    "$TEST/include/server-config-api.php"

grep -Fq "const RSM_BOOT_MOUNT = '/';" \
    "$TEST/include/server-config-api.php"

echo
echo "=== Rejected Save Integrity ==="

[[ "$(sha256sum "$TEST/servers.json")" == "$ORIGINAL" ]]
[[ ! -e "$TEST/servers.json.bak" ]]

echo "PASS - Registry and backup preserved"
PASSED=$((PASSED + 1))

echo
echo "=== Request Validation ==="

check "Missing revision" \
    "$(request '{"action":"server_config_save"}')" 400

INVALID=$(jq -c '.config = "{invalid json"' <<< "$SAVE")

check "Invalid JSON payload" \
    "$(request "$INVALID")" 400

INVALID=$(jq -c '.config = "{}"' <<< "$SAVE")

check "Invalid registry schema" \
    "$(request "$INVALID")" 400

INVALID=$(jq -c '.revision = "invalid"' <<< "$SAVE")

check "Invalid revision format" \
    "$(request "$INVALID")" 400

echo
echo "=== Successful Save ==="

RESPONSE=$(request "$SAVE")

check "Save with all safety conditions satisfied" \
    "$RESPONSE" 200

jq -e '.response.changed == true' \
    <<< "$RESPONSE" >/dev/null

[[ -f "$TEST/servers.json.bak" ]]

check "Stale revision rejected" \
    "$(request "$SAVE")" 409

RESPONSE=$(request "$GET")

check "Read saved configuration" \
    "$RESPONSE" 200

jq -e \
    '.response.config.servers[0].id == "test-server"' \
    <<< "$RESPONSE" >/dev/null

echo
echo "=== Local Host HTTP Protection ==="

REVISION=$(jq -er '.response.revision' <<< "$RESPONSE")

LOCAL_CONFIG=$(jq -c '
    .servers += [
        (.servers[0] |
            .id = "local-host" |
            .name = "Local Host" |
            .management_ip = "192.0.2.100" |
            .webgui_url = "https://192.0.2.100" |
            .local_host = true |
            .power_management = false |
            .kvm.port = 1 |
            .kvm.port_id = "1.2"
        )
    ]
' <<< "$CONFIG")

makeSave() {
    jq -nc \
        --arg revision "$REVISION" \
        --arg config "$1" \
        '{action:"server_config_save",revision:$revision,config:$config}'
}

RESPONSE=$(request "$(makeSave "$LOCAL_CONFIG")")

check "Local Host registration allowed" "$RESPONSE" 200

REVISION=$(jq -er '.response.revision' <<< "$RESPONSE")

RENAMED=$(jq -c \
    '.servers[1].name = "Renamed Local Host"' \
    <<< "$LOCAL_CONFIG")

RESPONSE=$(request "$(makeSave "$RENAMED")")

check "Local Host rename allowed" "$RESPONSE" 200

REVISION=$(jq -er '.response.revision' <<< "$RESPONSE")

REGISTRY_HASH=$(sha256sum "$TEST/servers.json")
BACKUP_HASH=$(sha256sum "$TEST/servers.json.bak")

INVALID=$(jq -c 'del(.servers[1])' <<< "$RENAMED")

check "Local Host removal blocked by API" \
    "$(request "$(makeSave "$INVALID")")" 409

INVALID=$(jq -c '.servers[1].kvm.port = 2' <<< "$RENAMED")

check "Local Host port change blocked by API" \
    "$(request "$(makeSave "$INVALID")")" 409

INVALID=$(jq -c '.servers[1].local_host = false' <<< "$RENAMED")

check "Local Host flag removal blocked by API" \
    "$(request "$(makeSave "$INVALID")")" 409

INVALID=$(jq -c \
    '.servers[1].management_ip = "192.0.2.101"' \
    <<< "$RENAMED")

check "Foreign Local Host IP blocked by API" \
    "$(request "$(makeSave "$INVALID")")" 409

INVALID=$(jq -c '
    .servers[1].management_ip = "192.0.2.101" |
    .servers[0].management_ip = "192.0.2.100"
' <<< "$RENAMED")

RESPONSE=$(request "$(makeSave "$INVALID")")

check "Local IP power management blocked by API" \
    "$RESPONSE" 409

jq -e '.response.error ==
    "Power management cannot target a local IP address"' \
    <<< "$RESPONSE" >/dev/null

[[ "$(sha256sum "$TEST/servers.json")" == "$REGISTRY_HASH" ]]
[[ "$(sha256sum "$TEST/servers.json.bak")" == "$BACKUP_HASH" ]]

echo "PASS - Protected registry and backup preserved"
PASSED=$((PASSED + 1))

echo
echo "SUCCESS - $PASSED configuration safety tests passed"

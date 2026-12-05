#!/bin/bash
set -euo pipefail
umask 077

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$ROOT/source/usr/local/emhttp/plugins/remote.server.manager/include"

TEST="$(mktemp -d /tmp/rsm-config-safety.XXXXXX)"
trap 'rm -rf -- "$TEST"' EXIT

mkdir -p "$TEST/runtime" "$TEST/cache"
cp -a "$SOURCE" "$TEST/include"

# Isolate all relevant production paths.
sed -i \
    -e "s|/run/remote-server-manager|$TEST/runtime|g" \
    -e "s|/mnt/cache/.kvm|$TEST/cache|g" \
    -e "s|'/mnt/cache'|'/'|g" \
    "$TEST/include/jobs.php"

sed -i \
    "s|/var/lock/unraid2-control.lock|$TEST/management.lock|g" \
    "$TEST/include/server-config-api.php"

sed -i \
    "s|/boot/config/plugins/remote.server.manager/servers.json|$TEST/servers.json|g" \
    "$TEST/include/servers.php"

# Verify isolation before executing PHP.
grep -Fq "$TEST/runtime" "$TEST/include/jobs.php"
grep -Fq "$TEST/cache" "$TEST/include/jobs.php"
grep -Fq "$TEST/management.lock" "$TEST/include/server-config-api.php"
grep -Fq "$TEST/servers.json" "$TEST/include/servers.php"

if grep -Eq \
    '/run/remote-server-manager|/mnt/cache|/var/lock/unraid2-control.lock|/boot/config/plugins/remote.server.manager/servers.json' \
    "$TEST/include/jobs.php" \
    "$TEST/include/server-config-api.php" \
    "$TEST/include/servers.php"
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
echo "=== Safety Switch ==="

touch "$TEST/runtime/power-enabled"

check "Power management enabled" \
    "$(request "$SAVE")" 409

rm "$TEST/runtime/power-enabled"

echo
echo "=== Pending Operations ==="

for MARKER in \
    server-start.pending \
    unraid2-start.pending \
    unraid2-stop.pending
do
    touch "$TEST/cache/$MARKER"

    check "Pending marker: $MARKER" \
        "$(request "$SAVE")" 409

    rm "$TEST/cache/$MARKER"
done

ln -s "$TEST/missing" "$TEST/cache/server-start.pending"

check "Dangling pending marker" \
    "$(request "$SAVE")" 409

rm "$TEST/cache/server-start.pending"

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
    exec 9>"$TEST/management.lock"
    flock -n 9

    check "Management lock occupied" \
        "$(request "$SAVE")" 409
)

PASSED=$((PASSED + 1))

echo
echo "=== Storage Availability ==="

mv "$TEST/cache" "$TEST/cache.offline"

check "Pending storage unavailable" \
    "$(request "$SAVE")" 409

mv "$TEST/cache.offline" "$TEST/cache"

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
echo "SUCCESS - $PASSED configuration safety tests passed"

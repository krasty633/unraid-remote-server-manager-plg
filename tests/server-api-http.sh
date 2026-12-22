#!/bin/bash

set -euo pipefail
umask 077

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/include"

TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT

cp -a "$SOURCE/." "$TMP/"

CONFIG="$TMP/servers.json"

sed -i \
    "s|/boot/config/plugins/remote.server.manager/servers.json|$CONFIG|" \
    "$TMP/servers.php"

cp "$REPO/tests/fixtures/servers.json" "$CONFIG"

cat > "$TMP/request.php" <<'PHP'
<?php

declare(strict_types=1);

$_SERVER['REQUEST_METHOD'] = $argv[1] ?? 'POST';
$_POST['action'] = $argv[2] ?? 'server_list';

if (($argv[3] ?? 'validated') === 'validated') {
    function csrf_terminate(): never
    {
        exit(1);
    }
}

register_shutdown_function(function (): void {
    fwrite(STDERR, 'HTTP_STATUS=' .
        (http_response_code() ?: 200) . PHP_EOL);
});

require __DIR__ . '/backend.php';
PHP

PASSED=0

request() {
    local RC=0

    php -d auto_prepend_file= -d display_errors=stderr -d error_reporting=-1 \
        "$TMP/request.php" "$@" \
        > "$TMP/response.json" \
        2> "$TMP/response.stderr" || RC=$?

    if (( RC != 0 )); then
        echo "ERROR - PHP request failed (Exit Code: $RC)"
        echo "Request: $*"
        echo "=== PHP STDOUT ==="
        cat "$TMP/response.json"
        echo "=== PHP STDERR ==="
        cat "$TMP/response.stderr"
        exit "$RC"
    fi
}

check() {
    local NAME="$1"
    local HTTP="$2"
    local FILTER="$3"

    if grep -qx "HTTP_STATUS=$HTTP" "$TMP/response.stderr" &&
        jq -e "$FILTER" "$TMP/response.json" >/dev/null; then
        echo "PASS - $NAME"
        PASSED=$((PASSED + 1))
    else
        echo "FAIL - $NAME"
        cat "$TMP/response.json"
        cat "$TMP/response.stderr"
        exit 1
    fi
}

echo "=== Server List API Regression Tests ==="

request POST server_list
check "Valid server list" 200 \
    '.ok == true and .count == 3 and (.servers | length) == 3'

request GET server_list
check "GET request rejected" 405 \
    '.ok == false'

request POST server_list unvalidated
check "Missing request validation rejected" 503 \
    '.ok == false'

request POST invalid_action
check "Unknown action rejected" 400 \
    '.ok == false'

mv "$CONFIG" "$CONFIG.bak"

request POST server_list
check "Missing configuration listed as empty" 200 \
    '.ok == true and .count == 0'

printf '{invalid json' > "$CONFIG"

request POST server_list
check "Malformed JSON rejected" 503 \
    '.ok == false'

jq '.schema_version = 99' "$CONFIG.bak" > "$CONFIG"

request POST server_list
check "Unsupported schema rejected" 503 \
    '.ok == false'

jq '.servers[1].kvm.port = 0' \
    "$CONFIG.bak" > "$CONFIG"

request POST server_list
check "Duplicate KVM assignment rejected" 503 \
    '.ok == false'

jq '.servers = []' "$CONFIG.bak" > "$CONFIG"

request POST server_list
check "Empty registry accepted" 200 \
    '.ok == true and .count == 0 and .servers == []'

jq '
    .servers[0].password = "test-secret" |
    .servers[0].kvm.token = "test-token" |
    .servers[0].timeouts.internal = "test-internal"
' "$CONFIG.bak" > "$CONFIG"

request POST server_list
check "Additional fields not exposed" 200 \
    '.ok == true and
     (.servers[0] | has("password") | not) and
     (.servers[0].kvm | has("token") | not) and
     (.servers[0].timeouts | has("internal") | not)'

cp "$CONFIG.bak" "$CONFIG"

request POST server_list
check "Configuration recovery" 200 \
    '.ok == true and .count == 3'

echo
echo "SUCCESS - All $PASSED Server List API tests passed"

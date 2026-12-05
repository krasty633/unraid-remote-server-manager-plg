#!/bin/bash

set -euo pipefail
umask 077

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager"

TMP=$(mktemp -d)
trap 'rm -rf -- "$TMP"' EXIT

mkdir -p "$TMP/include" "$TMP/scripts"

cp -a "$SOURCE/include/." "$TMP/include/"
cp "$REPO/tests/fixtures/servers.json" "$TMP/servers.json"

sed -i \
    "s|/boot/config/plugins/remote.server.manager/servers.json|$TMP/servers.json|" \
    "$TMP/include/servers.php"

cat > "$TMP/scripts/kvm-switch.sh" <<'MOCK'
#!/bin/bash

set -euo pipefail

printf '%s %s\n' "$1" "$2" \
    > "$(dirname "$0")/invocation.log"

RC="${MOCK_EXIT:-0}"

if (( RC != 0 )); then
    exit "$RC"
fi

if [[ "${MOCK_INVALID:-0}" == "1" ]]; then
    echo '{invalid json'
    exit 0
fi

PORT="$1"
PORT_ID="$2"

if [[ "${MOCK_MISMATCH:-0}" == "1" ]]; then
    PORT_ID="99.99"
fi

jq -n \
    --argjson port "$PORT" \
    --arg id "$PORT_ID" \
    --argjson timestamp "$(date +%s)" \
    '{
        ok: true,
        active_port: $port,
        active_id: $id,
        kvm_url: "https://kvm.example.invalid",
        synced: true,
        observed_at: $timestamp
    }'
MOCK

cat > "$TMP/request.php" <<'PHP'
<?php

declare(strict_types=1);

$_SERVER['REQUEST_METHOD'] = $argv[1] ?? 'POST';

$_POST['action'] = 'server_kvm_switch';
$_POST['server_id'] = $argv[2] ?? '';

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

request() {
    rm -f "$TMP/scripts/invocation.log"

    php -d auto_prepend_file= \
        -d display_errors=stderr \
        -d error_reporting=-1 \
        "$TMP/request.php" "$@" \
        > "$TMP/response.json" \
        2> "$TMP/response.stderr"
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

no_invocation() {
    [[ ! -e "$TMP/scripts/invocation.log" ]] || {
        echo "FAIL - Unexpected switching invocation"
        exit 1
    }
}

echo "=== KVM Switching API Regression Tests ==="

request POST unraid1
check "Local host KVM selection" 200 \
    '.ok == true and .active_port == 0 and .active_id == "1.1"'
grep -qx '0 1.1' "$TMP/scripts/invocation.log"

request POST omv
check "OMV KVM selection" 200 \
    '.ok == true and .active_port == 1 and .active_id == "1.2"'
grep -qx '1 1.2' "$TMP/scripts/invocation.log"

request POST unraid2
check "Unraid2 KVM selection" 200 \
    '.ok == true and .active_port == 2 and .active_id == "1.3"'
grep -qx '2 1.3' "$TMP/scripts/invocation.log"

request GET unraid2
check "GET rejected" 405 '.ok == false'
no_invocation

request POST unraid2 unvalidated
check "Missing request validation" 503 '.ok == false'
no_invocation

request POST '../../etc'
check "Invalid server ID" 400 '.ok == false'
no_invocation

request POST unknown
check "Unknown server ID" 404 '.ok == false'
no_invocation

cp "$TMP/servers.json" "$TMP/servers.json.bak"

jq '.servers[1].enabled = false' \
    "$TMP/servers.json.bak" > "$TMP/servers.json"

request POST omv
check "Disabled server rejected" 403 '.ok == false'
no_invocation

cp "$TMP/servers.json.bak" "$TMP/servers.json"

MOCK_EXIT=75 request POST unraid2
check "Worker busy" 409 '.ok == false'

MOCK_EXIT=76 request POST unraid2
check "Pending power operation" 409 '.ok == false'

MOCK_EXIT=77 request POST unraid2
check "Power safety switch enabled" 403 '.ok == false'

MOCK_EXIT=124 request POST unraid2
check "Switching timeout" 504 '.ok == false'

MOCK_EXIT=1 request POST unraid2
check "Provider failure" 503 '.ok == false'

MOCK_INVALID=1 request POST unraid2
check "Malformed provider response" 502 '.ok == false'

MOCK_MISMATCH=1 request POST unraid2
check "Incorrect selected port" 502 '.ok == false'

rm "$TMP/servers.json"

request POST unraid2
check "Missing registry" 503 '.ok == false'
no_invocation

echo
echo "SUCCESS - All $PASSED KVM Switching API tests passed"

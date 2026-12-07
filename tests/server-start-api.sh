#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/include"

TEST=$(mktemp -d /tmp/rsm-start-api.XXXXXX)
trap 'rm -rf -- "$TEST"' EXIT

export TEST
REVISION="1111111111111111111111111111111111111111111111111111111111111111"
export REVISION

mkdir -p "$TEST/runtime" "$TEST/state"

cp "$SOURCE/jobs.php" "$TEST/jobs.php"
cp "$SOURCE/settings.php" "$TEST/settings.php"

sed -i \
    -e "s|/boot/config/plugins/remote.server.manager/settings.json|$TEST/settings.json|g" \
    -e "s|'/boot'|'/'|g" \
    "$TEST/settings.php"

sed -i \
    -e "s|/run/remote-server-manager|$TEST/runtime|g" \
    -e "s|/usr/local/emhttp/plugins/remote.server.manager/scripts/launcher.sh|$TEST/mock-launcher.sh|g" \
    -e "s|/boot/config/plugins/remote.server.manager/state|$TEST/state|g" \
    -e "s|'/boot'|'/'|g" \
    "$TEST/jobs.php"

echo "=== Isolation Validation ==="

grep -Fq "string \$directory = '$TEST/state'" \
    "$TEST/jobs.php"

grep -Fq "string \$mountpoint = '/'" \
    "$TEST/jobs.php"

if grep -En \
    '/boot|/mnt/cache|/mnt/remotes|/run/remote-server-manager|/usr/local/emhttp/plugins' \
    "$TEST/jobs.php" "$TEST/settings.php"
then
    echo "FAIL - Production path detected"
    exit 1
fi

grep -Fq "$TEST/settings.json" "$TEST/settings.php"

grep -Fq "string \$mountpoint = '/'" \
    "$TEST/settings.php"

echo "PASS - Persistent state isolation verified"
echo "PASS - Persistent settings isolation verified"

grep -F "const RSM_RUNTIME = '$TEST/runtime';" \
    "$TEST/jobs.php" >/dev/null

grep -F "const RSM_LAUNCHER = '$TEST/mock-launcher.sh';" \
    "$TEST/jobs.php" >/dev/null

cat > "$TEST/mock-launcher.sh" <<'MOCK'
#!/bin/bash

set -euo pipefail

printf '%s\n' "$@" > "$TEST/launcher-args"

[[ $# -eq 3 ]] || exit 64
[[ "$3" =~ ^[a-f0-9]{64}$ ]] || exit 64
[[ "$1" == "server_start" ]] || exit 64
[[ "$2" == "test-server" ]] || exit 76

[[ "$3" == "$REVISION" ]] || exit 79

RC="${MOCK_EXIT:-0}"

if (( RC != 0 )); then
    exit "$RC"
fi

echo "12345678-1234-1234-1234-123456789abc"
MOCK

cat > "$TEST/request.php" <<'PHP'
<?php

declare(strict_types=1);

function respond(array $data, int $code = 200): never
{
    echo json_encode([
        'http_status' => $code,
        'response' => $data
    ], JSON_THROW_ON_ERROR);

    exit;
}

require __DIR__ . '/jobs.php';

$_POST = json_decode($argv[1], true, 512, JSON_THROW_ON_ERROR);

startJob();
PHP

request() {
    rm -f "$TEST/launcher-args"

    /usr/bin/php -d auto_prepend_file= \
        "$TEST/request.php" "$1"
}

assert_status() {
    local EXPECTED="$1"

    jq -e --argjson code "$EXPECTED" \
        '.http_status == $code' \
        <<< "$RESPONSE" >/dev/null
}

VALID='{"operation":"server_start","server_id":"test-server","revision":"1111111111111111111111111111111111111111111111111111111111111111"}'

RESPONSE=$(request "$VALID")
assert_status 202

jq -e '
    .response.ok == true and
    .response.job_id == "12345678-1234-1234-1234-123456789abc"
' <<< "$RESPONSE" >/dev/null

echo "PASS 01 - Valid start request accepted"

printf '%s\n' server_start test-server "$REVISION" |
    cmp - "$TEST/launcher-args"

echo "PASS 02 - Exact launcher arguments"

RESPONSE=$(request '{"operation":"server_start","revision":"1111111111111111111111111111111111111111111111111111111111111111"}')
assert_status 400
[[ ! -e "$TEST/launcher-args" ]]

echo "PASS 03 - Missing server ID rejected"

RESPONSE=$(request '{"operation":"server_start","server_id":"../invalid","revision":"1111111111111111111111111111111111111111111111111111111111111111"}')
assert_status 400
[[ ! -e "$TEST/launcher-args" ]]

echo "PASS 04 - Invalid server ID rejected"

RESPONSE=$(request '{"operation":"server_start","server_id":["test-server"],"revision":"1111111111111111111111111111111111111111111111111111111111111111"}')
assert_status 400
[[ ! -e "$TEST/launcher-args" ]]

echo "PASS 05 - Array server ID rejected"

RESPONSE=$(request '{"operation":"server_start","server_id":123,"revision":"1111111111111111111111111111111111111111111111111111111111111111"}')
assert_status 400
[[ ! -e "$TEST/launcher-args" ]]

echo "PASS 06 - Numeric server ID rejected"

RESPONSE=$(request '{"operation":"server_start","server_id":"unknown-server","revision":"1111111111111111111111111111111111111111111111111111111111111111"}')
assert_status 409

echo "PASS 07 - Unknown server rejected"

RESPONSE=$(request '{"operation":"invalid"}')
assert_status 400
[[ ! -e "$TEST/launcher-args" ]]

echo "PASS 08 - Invalid operation rejected"

for MAPPING in 75:409 76:409 77:403 78:503 79:409 69:503 1:503; do
    export MOCK_EXIT="${MAPPING%:*}"

    RESPONSE=$(request "$VALID")
    assert_status "${MAPPING#*:}"

    echo "PASS - Launcher exit $MOCK_EXIT mapped to HTTP ${MAPPING#*:}"
done

unset MOCK_EXIT

echo
echo "=== Revision Regression Tests ==="

for MODE in missing invalid empty array numeric; do
    case "$MODE" in
        missing)
            PAYLOAD=$(jq -c 'del(.revision)' <<< "$VALID")
            ;;
        invalid)
            PAYLOAD=$(jq -c '.revision = "invalid"' <<< "$VALID")
            ;;
        empty)
            PAYLOAD=$(jq -c '.revision = ""' <<< "$VALID")
            ;;
        array)
            PAYLOAD=$(jq -c '.revision = []' <<< "$VALID")
            ;;
        numeric)
            PAYLOAD=$(jq -c '.revision = 123' <<< "$VALID")
            ;;
    esac

    RESPONSE=$(request "$PAYLOAD")

    assert_status 400
    [[ ! -e "$TEST/launcher-args" ]]

    echo "PASS - $MODE revision rejected before launcher"
done

STALE=$(printf '%064d' 0)

PAYLOAD=$(jq -c --arg revision "$STALE"     '.revision = $revision' <<< "$VALID")

RESPONSE=$(request "$PAYLOAD")

assert_status 409

jq -e '
    .response.ok == false and
    .response.error ==
        "Configuration changed. Refresh server overview."
' <<< "$RESPONSE" >/dev/null

echo "PASS - Stale revision rejected"

echo
echo "SUCCESS - All 21 server start API tests passed"

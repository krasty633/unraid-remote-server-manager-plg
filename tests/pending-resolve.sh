#!/bin/bash

set -euo pipefail
umask 077

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/include"

TEST="$(mktemp -d /tmp/rsm-pending-resolve.XXXXXX)"
trap 'rm -rf -- "$TEST"' EXIT

RUNTIME="$TEST/runtime"
STATE="$TEST/state"

mkdir -p "$RUNTIME" "$STATE" "$TEST/include"

for FILE in jobs settings servers server-api local-network \
            server-config-api pending-api; do
    sed \
        -e "s|/boot/config/plugins/remote.server.manager/state|$STATE|g" \
        -e "s|/boot/config/plugins/remote.server.manager/settings.json|$TEST/settings.json|g" \
        -e "s|/boot/config/plugins/remote.server.manager/servers.json|$TEST/servers.json|g" \
        -e "s|/run/remote-server-manager|$RUNTIME|g" \
        -e "s|'/boot'|'/'|g" \
        "$SOURCE/$FILE.php" > "$TEST/include/$FILE.php"
done

if grep -En "/boot|/run/remote-server-manager" "$TEST/include/"*.php; then
    echo "FAIL - Production path detected"
    exit 1
fi

cat > "$TEST/api.php" <<'PHP'
<?php

declare(strict_types=1);

function respond(array $data, int $code = 200): never
{
    echo json_encode(['http_code' => $code] + $data), PHP_EOL;
    exit;
}

require __DIR__ . '/include/pending-api.php';

if ($argv[1] === 'status') {
    echo json_encode(readPendingOperation()), PHP_EOL;
    exit;
}

$_POST['started_at'] = $argv[2] ?? null;
pendingResolve();
PHP

PASS=0
FAIL=0

check() {
    local NAME="$1"
    shift

    if "$@"; then
        echo "PASS - $NAME"
        PASS=$((PASS + 1))
    else
        echo "FAIL - $NAME"
        FAIL=$((FAIL + 1))
    fi
}

api() {
    /usr/bin/php -d auto_prepend_file= "$TEST/api.php" "$@" 2>/dev/null
}

PENDING="$STATE/server-start.pending"
RESOLVED="$STATE/server-start.resolved.json"

write_marker() {
    printf '{"server_id":"omv","management_ip":"192.0.2.20","port":1,"port_id":"1.2","started_at":1700000000}\n' \
        > "$PENDING"
}

check "No marker reports null" \
    [ "$(api status)" == "null" ]

write_marker
check "Marker details reported" \
    [ "$(api status)" == '{"resolvable":true,"server_id":"omv","started_at":1700000000}' ]

OUT=$(api resolve 1699999999)
check "Wrong timestamp rejected" grep -Fq '"http_code":409' <<< "$OUT"
check "Marker kept after mismatch" [ -f "$PENDING" ]

OUT=$(api resolve "abc")
check "Malformed timestamp rejected" grep -Fq '"http_code":400' <<< "$OUT"

(
    flock -n 8
    OUT=$(api resolve 1700000000)
    grep -Fq '"http_code":409' <<< "$OUT" &&
        grep -Fq 'Operation in progress' <<< "$OUT"
) 8>>"$RUNTIME/worker.lock"
check "Running operation blocks resolution" [ $? -eq 0 ]
check "Marker kept while operation runs" [ -f "$PENDING" ]

(
    flock -n 9
    OUT=$(api resolve 1700000000)
    grep -Fq '"http_code":409' <<< "$OUT"
) 9>>"$RUNTIME/management.lock"
check "KVM operation blocks resolution" [ $? -eq 0 ]

# A status request holding the worker lock (shared) briefly must
# not make the resolution fail.
(
    exec 7>>"$RUNTIME/worker.lock"
    flock -s 7
    sleep 1
) &
HOLDER=$!
sleep 0.2

OUT=$(RSM_LOCK_WAIT=3 api resolve 1700000000)
wait "$HOLDER"
check "Matching timestamp resolves while status lock is held briefly" \
    grep -Fq '"ok":true,"resolved":true,"server_id":"omv"' <<< "$OUT"
check "Pending marker removed" [ ! -e "$PENDING" ]
check "Resolved marker kept for reference" \
    grep -Fq '"server_id":"omv"' "$RESOLVED"

OUT=$(api resolve 1700000000)
check "Second resolution reports conflict" \
    grep -Fq '"http_code":409' <<< "$OUT"

printf 'not-json\n' > "$PENDING"
check "Unreadable marker still resolvable" \
    [ "$(api status)" == '{"resolvable":true,"server_id":null,"started_at":null}' ]
OUT=$(api resolve "")
check "Unreadable marker resolved with empty timestamp" \
    grep -Fq '"resolved":true' <<< "$OUT"

mkdir "$PENDING"
check "Directory marker not resolvable" \
    [ "$(api status)" == '{"resolvable":false,"server_id":null,"started_at":null}' ]
OUT=$(api resolve "")
check "Directory marker resolution refused" \
    grep -Fq 'Remove it manually' <<< "$OUT"
check "Directory marker untouched" [ -d "$PENDING" ]

echo
echo "Passed: $PASS"
echo "Failed: $FAIL"

[[ "$FAIL" -eq 0 ]]

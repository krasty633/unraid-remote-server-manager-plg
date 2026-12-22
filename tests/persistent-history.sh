#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager"

TEST=$(mktemp -d /tmp/rsm-persistent.XXXXXX)
trap 'rm -rf -- "$TEST"' EXIT

RUNTIME="$TEST/runtime"
HISTORY="$TEST/data/history"

mkdir -p "$RUNTIME" "$TEST/data/state"

sed \
    -e "s|^HISTORY_DIR=.*|HISTORY_DIR=\"$HISTORY\"|" \
    -e 's|mountpoint -q /boot|mountpoint -q "${MOCK_MOUNT:-/}"|' \
    "$SOURCE/scripts/persist-history.sh" > "$TEST/persist.sh"

cp "$SOURCE/include/settings.php" "$SOURCE/include/history-api.php" "$TEST/"

sed \
    -e "s|/run/remote-server-manager|$RUNTIME|g" \
    -e "s|/boot/config/plugins/remote.server.manager/state|$TEST/data/state|g" \
    "$SOURCE/include/jobs.php" > "$TEST/jobs.php"

if grep -n '/boot/config' "$TEST/persist.sh" "$TEST/jobs.php"; then
    echo "FAIL - Production path detected"
    exit 1
fi

cat > "$TEST/api.php" <<'PHP'
<?php

function respond(array $data, int $code = 200): never
{
    echo json_encode(
        ['http' => $code] + $data,
        JSON_INVALID_UTF8_SUBSTITUTE
    );
    exit;
}

require __DIR__ . '/history-api.php';

if ($argv[1] === 'last') {
    respond(['last' => readPowerHistory()]);
}

if ($argv[1] === 'list') {
    historyList();
}

$_POST['record'] = $argv[2];
historyLog();
PHP

api() {
    /usr/bin/php -d auto_prepend_file= -d display_errors=1 \
        -d error_reporting=-1 "$TEST/api.php" "$@"
}

uuid() {
    printf '11111111-1111-4111-8111-%012d' "$1"
}

# record <number> [jq filter]
record() {
    jq -n --arg id "$(uuid "$1")" --argjson started "$((1700000000 + $1))" '{
        job: {
            id: $id, action: "server_start", server_id: "test-server",
            status: "completed", pid: 1, started: $started,
            finished: ($started + 60), exit_code: 0
        },
        duration_seconds: 60,
        archived_at: ($started + 60),
        log: "log of \($id)\n"
    } | '"${2:-.}" > "$RUNTIME/last-power.json"
}

persist() {
    bash "$TEST/persist.sh" "$RUNTIME"
}

count() {
    find "$HISTORY" -type f | wc -l
}

api list | jq -e '.http == 200 and .records == [] and .unreadable == 0' >/dev/null
api last | jq -e '.last == null' >/dev/null
persist
[[ ! -e "$HISTORY" ]]

echo "PASS 01 - Empty history"

record 1
persist
persist
[[ "$(count)" -eq 1 ]]
jq -e '.schema_version == 1 and .log_truncated == false' \
    "$HISTORY/001700000001-$(uuid 1).json" >/dev/null

echo "PASS 02 - Record saved once"

for FILTER in \
    '.job.action = "start"' \
    '.job.id = "../../evil"' \
    '.job.started = 1.5' \
    'del(.job.server_id)'
do
    record 2 "$FILTER"
    persist
    [[ "$(count)" -eq 1 ]]
done

echo "PASS 03 - Unsuitable records skipped"

record 3
RC=0
MOCK_MOUNT="$TEST" persist 2>/dev/null || RC=$?
[[ "$RC" -ne 0 && "$(count)" -eq 1 ]]

echo "PASS 04 - Nothing written while /boot is not mounted"

record 4 '.log = ("x" * 70000) + "END"'
persist
jq -e '.log_truncated and (.log | length == 65536 and endswith("END"))' \
    "$HISTORY/001700000004-$(uuid 4).json" >/dev/null

echo "PASS 05 - Oversized log keeps its end"

: > "$HISTORY/001700000000-$(uuid 0).json"
touch "$HISTORY/notes.txt" "$HISTORY/.record.stale"

api list | jq -e '(.records | length) == 2 and .unreadable == 1' >/dev/null

for N in $(seq 5 60); do
    record "$N"
    persist
done

[[ "$(find "$HISTORY" -name '*.json' | wc -l)" -eq 50 ]]
[[ -e "$HISTORY/notes.txt" && ! -e "$HISTORY/.record.stale" ]]

api list | jq -e --arg newest "$(uuid 60)" --arg oldest "$(uuid 11)" '
    .unreadable == 0 and
    (.records | length) == 50 and
    (.records[0].record | endswith($newest)) and
    (.records[-1].record | endswith($oldest)) and
    (.records[0] | .server_id == "test-server" and
        .status == "completed" and .duration_seconds == 60 and
        (has("log") | not))
' >/dev/null

echo "PASS 06 - Last 50 records kept, damaged and stale files removed"

api log "001700000060-$(uuid 60)" |
    jq -e --arg id "$(uuid 60)" '.http == 200 and .log == "log of \($id)\n"' >/dev/null

for NAME in "../state/x" "001700000060" "" "001700000001-$(uuid 1)"; do
    api log "$NAME" | jq -e '.http == 404 and .ok == false' >/dev/null
done

echo "PASS 07 - Log returned for existing records only"

rm -- "$RUNTIME/last-power.json"
: > "$HISTORY/001700000099-$(uuid 99).json"
api last | jq -e --arg id "$(uuid 60)" '.last.job.id == $id' >/dev/null

echo "PASS 08 - Last operation available after a reboot"

mkdir "$TEST/elsewhere"
rm -r -- "$HISTORY"
ln -s "$TEST/elsewhere" "$HISTORY"
record 1
RC=0
persist 2>/dev/null || RC=$?
[[ "$RC" -ne 0 && -z "$(ls -A "$TEST/elsewhere")" ]]

echo "PASS 09 - Symlinked history directory rejected"

echo
echo "SUCCESS - All 9 persistent history tests passed"

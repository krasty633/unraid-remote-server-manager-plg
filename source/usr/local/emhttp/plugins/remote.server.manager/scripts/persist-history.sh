#!/bin/bash

# Copy the archived power operation to the flash drive.
#
# Usage: persist-history.sh <runtime directory>
#
# The caller holds the worker lock. History is informational only:
# callers must never let a failure here block a power operation.

set -euo pipefail
umask 077

HISTORY_DIR="/boot/config/plugins/remote.server.manager/history"
MAX_RECORDS=50
MAX_LOG_LENGTH=65536

RUNTIME="${1:?Runtime directory required}"
SOURCE="$RUNTIME/last-power.json"

[[ -f "$SOURCE" && ! -L "$SOURCE" ]] || exit 0

# The zero-padded start time makes names sort chronologically.
# Records of versions before 0.6 have no server and are skipped.
NAME=$(jq -r '
    .job |
    if (.action | IN("server_start", "server_shutdown")) and
       (.server_id | type == "string") and
       (.id | type == "string" and
            test("^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$")) and
       (.started | type == "number" and
            . == floor and . > 0 and . < 1e12)
    then
        (.started | tostring |
            ("000000000000" + .)[-12:]) + "-" + .id
    else "" end
' "$SOURCE")

[[ -n "$NAME" ]] || exit 0

mountpoint -q /boot || {
    echo "ERROR - Boot storage unavailable" >&2
    exit 1
}

TARGET="$HISTORY_DIR/$NAME.json"

[[ ! -e "$TARGET" ]] || exit 0

mkdir -p -- "$HISTORY_DIR"

[[ -d "$HISTORY_DIR" && ! -L "$HISTORY_DIR" ]] || {
    echo "ERROR - Invalid history directory" >&2
    exit 1
}

# Left over from an interrupted write.
rm -f -- "$HISTORY_DIR"/.record.*

TEMP=$(mktemp "$HISTORY_DIR/.record.XXXXXX")
trap 'rm -f -- "$TEMP"' EXIT

# Keep the end of an oversized log: it contains the result.
jq --argjson max "$MAX_LOG_LENGTH" '
    {schema_version: 1} + . |
    .log_truncated = (.log | length > $max) |
    if .log_truncated then .log |= .[-$max:] else . end
' "$SOURCE" > "$TEMP"

sync "$TEMP"
mv -fT -- "$TEMP" "$TARGET"

# Remove the oldest records. Unreadable ones age out as well.
shopt -s nullglob
RECORDS=("$HISTORY_DIR"/[0-9]*-*.json)

for (( I = 0; I < ${#RECORDS[@]} - MAX_RECORDS; I++ )); do
    rm -f -- "${RECORDS[I]}"
done

sync -f "$HISTORY_DIR"

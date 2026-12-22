#!/bin/bash

set -euo pipefail
umask 077

RUNTIME="/run/remote-server-manager"
ACTION="${1:-}"
JOB_ID="${2:-}"

source "$(dirname -- "${BASH_SOURCE[0]}")/history.sh"
source "$(dirname -- "${BASH_SOURCE[0]}")/syslog.sh"

LOG="$RUNTIME/operation.log"
STATE="$RUNTIME/operation.json"
LOCK="$RUNTIME/worker.lock"

SCRIPT_DIR="$(dirname -- "${BASH_SOURCE[0]}")"

case "$ACTION" in
    server_start) OPERATION="$SCRIPT_DIR/server-start.sh" ;;
    server_shutdown) OPERATION="$SCRIPT_DIR/server-shutdown.sh" ;;
    *) exit 64 ;;
esac

[[ -n "$JOB_ID" ]] || exit 64

# Verify the inherited lock descriptor.
[[ -e "/proc/$$/fd/9" ]] || exit 75
[[ "/proc/$$/fd/9" -ef "$LOCK" ]] || exit 75

flock -n 9 || exit 75

# Verify that this worker owns the reserved job.
jq -e \
    --arg id "$JOB_ID" \
    --arg action "$ACTION" \
    '.id == $id and
     .action == $action and
     .status == "queued"' \
    "$STATE" >/dev/null || exit 65

STARTED=$(jq -er '.started' "$STATE")

SERVER_ID=$(jq -er ".server_id" "$STATE")
[[ "$SERVER_ID" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] || exit 65

write_state() {
    local STATUS="$1"
    local CODE="${2:-null}"
    local FINISHED="${3:-null}"

    jq -n \
        --arg id "$JOB_ID" \
        --arg action "$ACTION" \
        --arg server_id "$SERVER_ID" \
        --arg status "$STATUS" \
        --argjson pid "$$" \
        --argjson started "$STARTED" \
        --argjson finished "$FINISHED" \
        --argjson exit_code "$CODE" \
        '{
            id: $id,
            action: $action,
            status: $status,
            pid: $pid,
            started: $started,
            finished: $finished,
            exit_code: $exit_code,
            server_id: $server_id
        }' > "$STATE.tmp"

    mv -f "$STATE.tmp" "$STATE"
}

finish() {
    local RC=$?
    local RESULT="completed"

    trap - EXIT

    if (( RC != 0 )); then
        RESULT="failed"
    fi

    write_state "$RESULT" "$RC" "$(date +%s)"

    if (( RC == 0 )); then
        rsm_syslog info "$JOB_ID" "$SERVER_ID" worker_finished "$RC"
    else
        rsm_syslog err "$JOB_ID" "$SERVER_ID" worker_finished "$RC"
    fi

    if ! archive_power_operation "$RUNTIME"; then
        rsm_syslog warning "$JOB_ID" "$SERVER_ID" history_archive_failed
        printf "[%s] WARNING - Power history archival failed\n" \
            "$(date "+%Y-%m-%d %H:%M:%S")" >> "$LOG"
    elif ! persist_power_operation "$RUNTIME"; then
        rsm_syslog warning "$JOB_ID" "$SERVER_ID" history_persist_failed
        printf "[%s] WARNING - Power history not saved to flash drive\n" \
            "$(date "+%Y-%m-%d %H:%M:%S")" >> "$LOG"
    fi

    exit "$RC"
}

trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

write_state "running"

rsm_syslog info "$JOB_ID" "$SERVER_ID" worker_started

printf '[%s] Worker started: %s\n' \
    "$(date '+%Y-%m-%d %H:%M:%S')" "$ACTION" >> "$LOG"

printf '[%s] Job ID: %s\n' \
    "$(date '+%Y-%m-%d %H:%M:%S')" "$JOB_ID" >> "$LOG"

RSM_JOB_ID="$JOB_ID" /bin/bash "$OPERATION" \
    "$SERVER_ID" >> "$LOG" 2>&1

printf '[%s] Worker completed successfully\n' \
    "$(date '+%Y-%m-%d %H:%M:%S')" >> "$LOG"

#!/bin/bash

# Archive the current power operation.
# The caller must hold the exclusive worker lock.

archive_power_operation() (
    set -euo pipefail
    umask 077

    local RUNTIME_DIR="${1:?Runtime directory required}"
    local STATE="$RUNTIME_DIR/operation.json"
    local LOG="$RUNTIME_DIR/operation.log"
    local HISTORY="$RUNTIME_DIR/last-power.json"
    local TEMP
    local ACTION

    [[ -f "$STATE" ]] || return 0

    # Reject invalid or incomplete job state. "status", "start" and
    # "stop" are actions of versions before 0.6 that may still be
    # archived after a live update.
    if ! jq -e '
        type == "object" and
        (.action | IN("status", "start", "stop", "server_start",
            "server_shutdown")) and
        (if .action | startswith("server_") then
            (.server_id | type == "string" and test("^[a-z0-9][a-z0-9_-]{0,63}$"))
         else true end) and
        (.status | IN("queued", "running", "completed", "failed")) and
        (.id | type == "string") and
        (.started | type == "number")
    ' "$STATE" >/dev/null; then
        echo "ERROR - Invalid job state" >&2
        return 1
    fi

    ACTION=$(jq -er '.action' "$STATE") || return 1

    # Never archive regular status jobs.
    [[ "$ACTION" != "status" ]] || return 0

    # Preserve an already archived operation.
    if [[ -f "$HISTORY" ]] && jq -e --slurpfile state "$STATE" '
        (.job == ($state[0] |
            if .status == "queued" or .status == "running"
            then .status = "interrupted" |
                 .finished = null | .exit_code = null
            else . end)) and
        (.log | type == "string") and
        (.archived_at | type == "number")
    ' "$HISTORY" >/dev/null 2>&1; then
        return 0
    fi

    if [[ ! -f "$LOG" ]]; then
        echo "ERROR - Operation log unavailable" >&2
        return 1
    fi

    TEMP=$(mktemp "$RUNTIME_DIR/.last-power.XXXXXX") || return 1

    trap 'rm -f -- "$TEMP"' EXIT

    jq -n \
        --slurpfile state "$STATE" \
        --rawfile log "$LOG" \
        --argjson archived_at "$(date +%s)" \
        '
        $state[0] as $original |

        (
            $original |
            if .status == "queued" or .status == "running"
            then
                .status = "interrupted" |
                .finished = null |
                .exit_code = null
            else
                .
            end
        ) as $job |

        {
            job: $job,

            duration_seconds: (
                if ($job.finished | type) == "number"
                then ([0, ($job.finished - $job.started)] | max)
                else null
                end
            ),

            archived_at: $archived_at,
            log: $log
        }
        ' > "$TEMP" || return 1

    chmod 600 "$TEMP" || return 1

    mv -fT -- "$TEMP" "$HISTORY" || return 1

    return 0
)

# Copy the archived operation to the flash drive. Bounded in time and
# without the inherited locks, so a slow or failing flash drive cannot
# hold up or block power operations.
persist_power_operation() {
    timeout -k 2 10 /bin/bash \
        "$(dirname -- "${BASH_SOURCE[0]}")/persist-history.sh" \
        "${1:?Runtime directory required}" \
        </dev/null >/dev/null 2>&1 8>&- 9>&-
}

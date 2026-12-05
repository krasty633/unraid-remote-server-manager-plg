#!/bin/bash

set -euo pipefail
umask 077

RUNTIME="/run/remote-server-manager"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKER="$SCRIPT_DIR/worker.sh"
VALIDATOR="$SCRIPT_DIR/validate-power.php"
PROFILE="$SCRIPT_DIR/start-profile.php"
REVISION_VALIDATOR="$SCRIPT_DIR/validate-revision.php"
POWER_ENABLE="$RUNTIME/power-enabled"
ACTION="${1:-}"
SERVER_ID="${2:-}"
REVISION="${3:-}"

source "$SCRIPT_DIR/history.sh"

case "$ACTION" in
    status|start|stop)
        [[ $# -eq 1 ]] || exit 64
        ;;
    server_start)
        [[ $# -eq 3 ]] || exit 64
        [[ "$REVISION" =~ ^[a-f0-9]{64}$ ]] || exit 64
        [[ "$SERVER_ID" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] ||
            exit 64
        ;;
    *)
        exit 64
        ;;
esac

install -d -m 700 "$RUNTIME"

exec 9>"$RUNTIME/worker.lock"
flock -n 9 || exit 75

if [[ "$ACTION" == "server_start" ]]; then
    [[ -r "$REVISION_VALIDATOR" ]] || exit 69

    /usr/bin/php -d auto_prepend_file= \
        "$REVISION_VALIDATOR" "$REVISION" || exit $?
fi

if [[ "$ACTION" != "status" ]]; then
    [[ -f "$POWER_ENABLE" ]] || exit 77

    if [[ -e /mnt/cache/.kvm/server-start.pending ]]; then
        exit 76
    fi

    if [[ "$ACTION" == "server_start" ]]; then
        [[ -r "$PROFILE" ]] || exit 69

        /usr/bin/php -d auto_prepend_file= \
            "$PROFILE" "$SERVER_ID" >/dev/null 2>&1 ||
            exit 76

        [[ ! -e /mnt/cache/.kvm/unraid2-start.pending ]] ||
            exit 76

        [[ ! -e /mnt/cache/.kvm/unraid2-stop.pending ]] ||
            exit 76
    else
        [[ -r "$VALIDATOR" ]] || exit 69

        /usr/bin/php "$VALIDATOR" "$ACTION" || exit 76
    fi
fi

[[ -r "$WORKER" ]] || exit 69

archive_power_operation "$RUNTIME" || exit 78

JOB_ID=$(cat /proc/sys/kernel/random/uuid)
STARTED=$(date +%s)

: > "$RUNTIME/operation.log"

jq -n \
    --arg id "$JOB_ID" \
    --arg action "$ACTION" \
    --arg server_id "$SERVER_ID" \
    --argjson started "$STARTED" \
    '{
        id: $id,
        action: $action,
        status: "queued",
        pid: null,
        started: $started,
        finished: null,
        exit_code: null
    } + (
        if $action == "server_start"
        then {server_id: $server_id}
        else {}
        end
    )' > "$RUNTIME/operation.json.tmp"

mv -f "$RUNTIME/operation.json.tmp" \
      "$RUNTIME/operation.json"

nohup setsid /bin/bash "$WORKER" "$ACTION" "$JOB_ID" \
    </dev/null >/dev/null 2>&1 &

printf '%s\n' "$JOB_ID"

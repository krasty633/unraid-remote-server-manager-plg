#!/bin/bash

set -euo pipefail
umask 077

RUNTIME="/run/remote-server-manager"
WORKER="/usr/local/emhttp/plugins/remote.server.manager/scripts/worker.sh"
VALIDATOR="/usr/local/emhttp/plugins/remote.server.manager/scripts/validate-power.php"
POWER_ENABLE="/run/remote-server-manager/power-enabled"
ACTION="${1:-}"

source "$(dirname -- "${BASH_SOURCE[0]}")/history.sh"

case "$ACTION" in
    status|start|stop) ;;
    *) exit 64 ;;
esac

install -d -m 700 "$RUNTIME"

exec 9>"$RUNTIME/worker.lock"
flock -n 9 || exit 75

# Validate power preconditions under the exclusive worker lock.
if [[ "$ACTION" != "status" ]]; then
    [[ -f "$POWER_ENABLE" ]] || exit 77
    [[ -r "$VALIDATOR" ]] || exit 69
    /usr/bin/php "$VALIDATOR" "$ACTION" || exit 76
fi

[[ -r "$WORKER" ]] || exit 69

# Preserve the previous power operation before replacing runtime data.
archive_power_operation "$RUNTIME" || exit 78

JOB_ID=$(cat /proc/sys/kernel/random/uuid)
STARTED=$(date +%s)

: > "$RUNTIME/operation.log"

jq -n \
    --arg id "$JOB_ID" \
    --arg action "$ACTION" \
    --argjson started "$STARTED" \
    '{
        id: $id,
        action: $action,
        status: "queued",
        pid: null,
        started: $started,
        finished: null,
        exit_code: null
    }' > "$RUNTIME/operation.json.tmp"

mv -f "$RUNTIME/operation.json.tmp" \
      "$RUNTIME/operation.json"

nohup setsid /bin/bash "$WORKER" "$ACTION" "$JOB_ID" \
    </dev/null >/dev/null 2>&1 &

printf '%s\n' "$JOB_ID"

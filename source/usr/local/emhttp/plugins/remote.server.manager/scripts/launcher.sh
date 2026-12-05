#!/bin/bash

set -euo pipefail
umask 077

RUNTIME="/run/remote-server-manager"
WORKER="/usr/local/emhttp/plugins/remote.server.manager/scripts/worker.sh"
ACTION="${1:-}"

case "$ACTION" in
    status) ;;
    *) exit 64 ;;
esac

install -d -m 700 "$RUNTIME"

exec 9>"$RUNTIME/worker.lock"
flock -n 9 || exit 75

[[ -r "$WORKER" ]] || exit 69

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

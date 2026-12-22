#!/bin/bash

set -euo pipefail
umask 077

RUNTIME="/run/remote-server-manager"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKER="$SCRIPT_DIR/worker.sh"
REVISION_VALIDATOR="$SCRIPT_DIR/validate-revision.php"
ACTION="${1:-}"
SERVER_ID="${2:-}"
REVISION="${3:-}"

source "$SCRIPT_DIR/history.sh"
source "$SCRIPT_DIR/preconditions.sh"

case "$ACTION" in
    server_start) PROFILE="$SCRIPT_DIR/start-profile.php" ;;
    server_shutdown) PROFILE="$SCRIPT_DIR/shutdown-profile.php" ;;
    *) exit 64 ;;
esac

[[ $# -eq 3 ]] || exit 64
[[ "$REVISION" =~ ^[a-f0-9]{64}$ ]] || exit 64
[[ "$SERVER_ID" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] || exit 64

install -d -m 700 "$RUNTIME"

# Wait briefly: status requests hold the lock for a moment.
exec 9>"$RUNTIME/worker.lock"
flock -w "${RSM_LOCK_WAIT:-3}" 9 || exit 75

[[ -r "$REVISION_VALIDATOR" ]] || exit 69

/usr/bin/php -d auto_prepend_file= \
    "$REVISION_VALIDATOR" "$REVISION" || exit $?

rsm_check_power || exit $?
rsm_check_storage || exit $?
rsm_check_no_pending || exit $?

[[ -r "$PROFILE" ]] || exit 69

/usr/bin/php -d auto_prepend_file= \
    "$PROFILE" "$SERVER_ID" >/dev/null 2>&1 ||
    exit 76

[[ -r "$WORKER" ]] || exit 69

archive_power_operation "$RUNTIME" || exit 78

# Catches up on an interrupted operation or an earlier flash failure.
persist_power_operation "$RUNTIME" || true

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
        exit_code: null,
        server_id: $server_id
    }' > "$RUNTIME/operation.json.tmp"

mv -f "$RUNTIME/operation.json.tmp" \
      "$RUNTIME/operation.json"

nohup setsid /bin/bash "$WORKER" "$ACTION" "$JOB_ID" \
    </dev/null >/dev/null 2>&1 &

printf '%s\n' "$JOB_ID"

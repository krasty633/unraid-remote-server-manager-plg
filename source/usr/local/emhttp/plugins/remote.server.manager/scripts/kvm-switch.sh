#!/bin/bash

set -euo pipefail
umask 077

PERSISTENT="/boot/config/plugins/remote.server.manager"
CONFIG="$PERSISTENT/secrets/credentials.conf"
LOCK="/run/remote-server-manager/management.lock"
RUNTIME="/run/remote-server-manager"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

PORT="${1:-}"
PORT_ID="${2:-}"
REVISION="${3:-}"
REVISION_VALIDATOR="$SCRIPT_DIR/validate-revision.php"

[[ $# -eq 3 ]] || exit 64
[[ "$REVISION" =~ ^[a-f0-9]{64}$ ]] || exit 64
[[ "$PORT" =~ ^(0|[1-9][0-9]{0,2})$ ]] || exit 64
(( PORT <= 255 )) || exit 64
[[ "$PORT_ID" =~ ^[1-9][0-9]*\.[1-9][0-9]*$ ]] || exit 64

source "$SCRIPT_DIR/preconditions.sh"

rsm_check_storage || exit $?
[[ -f "$CONFIG" && -r "$CONFIG" && ! -L "$CONFIG" ]] || exit 69

install -d -m 700 "$RUNTIME"

# Wait briefly: status requests hold these locks for a moment.
exec 8>"$RUNTIME/worker.lock"
flock -w "${RSM_LOCK_WAIT:-3}" 8 || exit 75

exec 9>"$LOCK"
flock -w "${RSM_KVM_LOCK_WAIT:-15}" 9 || exit 75

[[ -r "$REVISION_VALIDATOR" ]] || exit 69

/usr/bin/php -d auto_prepend_file= \
    "$REVISION_VALIDATOR" "$REVISION" || exit $?


rsm_check_no_pending || {
    echo "ERROR - $RSM_REASON" >&2
    exit 76
}

source "$SCRIPT_DIR/credentials.sh"
load_kvm_credentials "$CONFIG" || exit 69
source "$SCRIPT_DIR/providers/glinet-kvm.sh"

cleanup() {
    kvm_logout >&2 || true
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

kvm_login >&2

kvm_switch_port "$PORT" "$PORT_ID" >&2

kvm_verify_port "$PORT" "$PORT_ID" >&2

jq -n \
    --argjson port "$PORT" \
    --arg id "$PORT_ID" \
    --arg url "$KVM_URL" \
    --argjson timestamp "$(date +%s)" \
    '{
        ok: true,
        active_port: $port,
        active_id: $id,
        kvm_url: $url,
        synced: true,
        observed_at: $timestamp
    }'

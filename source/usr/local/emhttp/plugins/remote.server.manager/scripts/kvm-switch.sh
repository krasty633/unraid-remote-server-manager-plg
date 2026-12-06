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

mountpoint -q /boot || exit 69
[[ -f "$CONFIG" && -r "$CONFIG" && ! -L "$CONFIG" ]] || exit 69

STATE_DIR="$PERSISTENT/state"

[[ -d "$STATE_DIR" && ! -L "$STATE_DIR" &&
   -r "$STATE_DIR" && -x "$STATE_DIR" ]] || exit 69

PENDING="$STATE_DIR/server-start.pending"

install -d -m 700 "$RUNTIME"

exec 8>"$RUNTIME/worker.lock"
flock -n 8 || exit 75

exec 9>"$LOCK"
flock -n 9 || exit 75

[[ -r "$REVISION_VALIDATOR" ]] || exit 69

/usr/bin/php -d auto_prepend_file= \
    "$REVISION_VALIDATOR" "$REVISION" || exit $?

if [[ -e "$RUNTIME/power-enabled" || -L "$RUNTIME/power-enabled" ]]; then
    echo "ERROR - Disable power management before switching" >&2
    exit 77
fi

if [[ -e "$PENDING" || -L "$PENDING" ]]; then
    echo "ERROR - Unresolved server start operation" >&2
    exit 76
fi

source "$CONFIG"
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

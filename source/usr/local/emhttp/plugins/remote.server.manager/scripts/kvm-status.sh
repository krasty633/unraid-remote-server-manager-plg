#!/bin/bash

set -euo pipefail
umask 077

BASE="/mnt/cache/.kvm"
CONFIG="$BASE/credentials.conf"
LOCK="/var/lock/unraid2-control.lock"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

mountpoint -q /mnt/cache || exit 69
[[ -r "$CONFIG" ]] || exit 69

exec 9>"$LOCK"
flock -n 9 || exit 75

source "$CONFIG"
source "$SCRIPT_DIR/providers/glinet-kvm.sh"

cleanup() {
    kvm_logout >&2 || true
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

kvm_login >&2

SWITCH_STATE=$(kvm_get_switch_state)

ACTIVE_PORT=$(jq -er \
    '.result.summary.active_port' <<< "$SWITCH_STATE")

ACTIVE_ID=$(jq -er \
    '.result.summary.active_id' <<< "$SWITCH_STATE")

SYNCED=$(jq -r \
    '.result.summary.synced' <<< "$SWITCH_STATE")

PORTS=$(kvm_get_ports)

ATX=null

if [[ "$SYNCED" == "true" ]]; then
    if RESULT=$(kvm_get_atx_state "$ACTIVE_PORT" "$ACTIVE_ID"); then
        ATX="$RESULT"
    fi
fi

FINAL_STATE=$(kvm_get_switch_state)

if ! jq -e \
    --argjson port "$ACTIVE_PORT" \
    --arg id "$ACTIVE_ID" \
    '
        .result.summary.active_port == $port and
        .result.summary.active_id == $id and
        .result.summary.synced == true
    ' <<< "$FINAL_STATE" >/dev/null; then

    echo "ERROR - KVM selection changed or is unsynchronized" >&2
    exit 76
fi

jq -n \
    --argjson port "$ACTIVE_PORT" \
    --arg id "$ACTIVE_ID" \
    --argjson ports "$PORTS" \
    --argjson atx "$ATX" \
    --argjson timestamp "$(date +%s)" \
    '{
        ok: true,
        active_port: $port,
        active_id: $id,
        synced: true,
        ports: $ports,
        atx: $atx,
        observed_at: $timestamp
    }'

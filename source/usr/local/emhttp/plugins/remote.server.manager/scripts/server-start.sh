#!/bin/bash

set -euo pipefail
umask 077

BASE="/mnt/cache/.kvm"
CONFIG="$BASE/credentials.conf"
LOCK="/var/lock/unraid2-control.lock"
RUNTIME="/run/remote-server-manager"
PENDING="$BASE/server-start.pending"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SERVER_ID="${1:-}"

log() {
    printf '[%s] %s\n' "$(date '+%F %T')" "$*"
}

die() {
    log "ERROR - $*" >&2
    exit 1
}

network_status() {
    local RC=0

    /bin/ping -n -c 1 -W 1 -w 2 "$TARGET_IP" \
        >/dev/null 2>&1 || RC=$?

    case "$RC" in
        0) echo "ONLINE" ;;
        1) echo "UNREACHABLE" ;;
        *) echo "UNKNOWN" ;;
    esac
}

[[ $# -eq 1 ]] || exit 64
[[ "$SERVER_ID" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] || exit 64

mountpoint -q /mnt/cache ||
    die "Cache storage unavailable"

[[ -r "$CONFIG" ]] ||
    die "KVM configuration unavailable"

install -d -m 700 "$RUNTIME"

# Reuse the inherited worker lock when launched asynchronously.
if [[ -e "/proc/$$/fd/9" ]] &&
   [[ "/proc/$$/fd/9" -ef "$RUNTIME/worker.lock" ]]; then
    exec 8>&9
    flock -n 8 || exit 75
else
    exec 8>"$RUNTIME/worker.lock"
    flock -n 8 || exit 75
fi

exec 9>"$LOCK"
flock -n 9 || exit 75

[[ -f "$RUNTIME/power-enabled" ]] ||
    die "Power management disabled"

for MARKER in \
    "$PENDING" \
    "$BASE/unraid2-start.pending" \
    "$BASE/unraid2-stop.pending"
do
    [[ ! -e "$MARKER" ]] ||
        die "Unresolved power operation exists"
done

source "$CONFIG"
source "$SCRIPT_DIR/providers/glinet-kvm.sh"

PROFILE=$(
    /usr/bin/php -d auto_prepend_file= \
        "$SCRIPT_DIR/start-profile.php" "$SERVER_ID"
) || die "Start profile validation failed"

TARGET_IP=$(jq -er '.management_ip' <<< "$PROFILE")
PORT=$(jq -er '.port' <<< "$PROFILE")
PORT_ID=$(jq -er '.port_id' <<< "$PROFILE")
BOOT_TIMEOUT=$(jq -er '.boot_timeout' <<< "$PROFILE")
POLL_INTERVAL=$(jq -er '.poll_interval' <<< "$PROFILE")

cleanup() {
    kvm_logout >&2 || true
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

log "Server: $SERVER_ID"
log "Management IP: $TARGET_IP"
log "KVM port: $PORT_ID"

NETWORK=$(network_status)

[[ "$NETWORK" == "UNREACHABLE" ]] ||
    die "Start refused - network status: $NETWORK"

log "Authenticating with KVM"
kvm_login

log "Selecting KVM port $PORT_ID"
kvm_switch_port "$PORT" "$PORT_ID"

log "Waiting for ATX board"
STATE=$(kvm_wait_for_atx "$PORT" "$PORT_ID") ||
    die "ATX board unavailable"

jq -e '.power == "off"' <<< "$STATE" >/dev/null ||
    die "Server is not powered off"

[[ "$(network_status)" == "UNREACHABLE" ]] ||
    die "Network precondition changed"

[[ -f "$RUNTIME/power-enabled" ]] ||
    die "Power management disabled"

kvm_verify_port "$PORT" "$PORT_ID" ||
    die "KVM port verification failed"

# Persist the operation before issuing any physical command.
(
    set -o noclobber

    jq -n \
        --arg id "$SERVER_ID" \
        --arg ip "$TARGET_IP" \
        --argjson port "$PORT" \
        --arg port_id "$PORT_ID" \
        --argjson timestamp "$(date +%s)" '
        {
            server_id: $id,
            management_ip: $ip,
            port: $port,
            port_id: $port_id,
            started_at: $timestamp
        }
    ' > "$PENDING"
) || die "Unable to reserve pending operation"

sync

log "Sending single ATX power command"

kvm_power_on "$PORT" "$PORT_ID" ||
    die "Power command failed or uncertain - pending marker retained"

log "Waiting for server boot"

DEADLINE=$(( SECONDS + BOOT_TIMEOUT ))

while (( SECONDS < DEADLINE )); do
    STATE=$(kvm_get_atx_state "$PORT" "$PORT_ID") ||
        die "ATX verification failed - pending marker retained"

    NETWORK=$(network_status)
    POWER=$(jq -er '.power' <<< "$STATE")

    log "Power: $POWER | Network: $NETWORK"

    if jq -e '
        .enabled == true and
        .busy == false and
        .power == "on"
    ' <<< "$STATE" >/dev/null &&
        [[ "$NETWORK" == "ONLINE" ]]; then

        kvm_verify_port "$PORT" "$PORT_ID" ||
            die "Final port verification failed"

        rm -- "$PENDING"
        sync

        log "SUCCESS - Server powered on"
        exit 0
    fi

    sleep "$POLL_INTERVAL"
done

die "Boot verification timed out - pending marker retained"

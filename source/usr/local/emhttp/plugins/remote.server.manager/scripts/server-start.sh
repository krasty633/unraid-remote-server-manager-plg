#!/bin/bash

set -euo pipefail
umask 077

PERSISTENT="/boot/config/plugins/remote.server.manager"
CONFIG="$PERSISTENT/secrets/credentials.conf"
LOCK="/run/remote-server-manager/management.lock"
RUNTIME="/run/remote-server-manager"
STATE_DIR="$PERSISTENT/state"
PENDING="$STATE_DIR/server-start.pending"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SERVER_ID="${1:-}"

source "$SCRIPT_DIR/syslog.sh"

operation_event() {
    rsm_syslog "$1" "${RSM_JOB_ID:-}" "$SERVER_ID" "$2"
}

log() {
    printf '[%s] %s\n' "$(date '+%F %T')" "$*"
}

die() {
    log "ERROR - $*" >&2
    operation_event err operation_failed
    FAILURE_LOGGED=1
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

source "$SCRIPT_DIR/preconditions.sh"

[[ -f "$CONFIG" && -r "$CONFIG" && ! -L "$CONFIG" ]] ||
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

# Wait briefly: the KVM status request holds this lock for a moment.
exec 9>"$LOCK"
if ! flock -w "${RSM_KVM_LOCK_WAIT:-15}" 9; then
    log "ERROR - KVM controller busy, no power command sent" >&2
    exit 75
fi

# Checkpoint 1: before contacting the KVM.
rsm_check_storage && rsm_check_power && rsm_check_no_pending ||
    die "$RSM_REASON"

source "$SCRIPT_DIR/credentials.sh"
load_kvm_credentials "$CONFIG" ||
    die "KVM credentials invalid"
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
    local RC=$?

    if (( RC != 0 )) && [[ "${FAILURE_LOGGED:-0}" != "1" ]]; then
        operation_event err operation_failed
    fi

    kvm_logout >&2 || true
    return "$RC"
}

# No power command was sent: release the pending reservation so the
# failed attempt does not block further operations. The marker is
# only kept if it cannot be removed safely.
release_pending() {
    local REASON="$1"

    if rsm_check_storage &&
       [[ -f "$PENDING" && ! -L "$PENDING" ]] &&
       rm -- "$PENDING" &&
       sync -f "$STATE_DIR"; then
        operation_event info pending_released
        die "$REASON - no power command sent, pending operation released"
    fi

    die "$REASON - no power command sent, pending marker retained"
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
operation_event info kvm_authentication
kvm_login
operation_event info kvm_authenticated

log "Selecting KVM port $PORT_ID"
operation_event info kvm_port_selection
kvm_switch_port "$PORT" "$PORT_ID"
operation_event info kvm_port_verified

log "Waiting for ATX board"
STATE=$(kvm_wait_for_atx "$PORT" "$PORT_ID") ||
    die "ATX board unavailable"

jq -e '.power == "off"' <<< "$STATE" >/dev/null ||
    die "Server is not powered off"

[[ "$(network_status)" == "UNREACHABLE" ]] ||
    die "Network precondition changed"

# Checkpoint 2: the ATX wait can take a while. Do not reserve a
# pending operation if power management was disabled meanwhile.
rsm_check_power ||
    die "$RSM_REASON"

kvm_verify_port "$PORT" "$PORT_ID" ||
    die "KVM port verification failed"

operation_event info atx_precheck_passed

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

sync -f "$PENDING" ||
    die "Unable to persist pending operation"

operation_event info pending_created
operation_event info power_command_preparation

# Checkpoint 3: revalidate right before the physical command.
rsm_check_storage ||
    die "$RSM_REASON before power command"

[[ -f "$PENDING" && -s "$PENDING" && ! -L "$PENDING" ]] ||
    die "Pending marker unavailable before power command"

jq -e \
    --arg id "$SERVER_ID" \
    --arg ip "$TARGET_IP" \
    --argjson port "$PORT" \
    --arg port_id "$PORT_ID" '
    .server_id == $id and
    .management_ip == $ip and
    .port == $port and
    .port_id == $port_id and
    (.started_at | type == "number")
' "$PENDING" >/dev/null ||
    die "Pending marker invalid before power command"

[[ "$(network_status)" == "UNREACHABLE" ]] ||
    release_pending "Network precondition changed before power command"

kvm_verify_port "$PORT" "$PORT_ID" ||
    release_pending "KVM port changed before power command"

rsm_check_power ||
    release_pending "$RSM_REASON before power command"

log "Sending single ATX power command"

POWER_RC=0
kvm_power_on "$PORT" "$PORT_ID" || POWER_RC=$?

if (( POWER_RC == 2 )); then
    release_pending "Server not ready for power-on"
elif (( POWER_RC != 0 )); then
    die "Power command failed or uncertain - pending marker retained"
fi

operation_event info power_command_accepted

log "Waiting for server boot"
operation_event info boot_verification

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

        mountpoint -q /boot ||
            die "Boot storage unavailable during pending cleanup"

        [[ -d "$STATE_DIR" && ! -L "$STATE_DIR" ]] ||
            die "Persistent state directory unavailable during cleanup"

        [[ -f "$PENDING" && ! -L "$PENDING" ]] ||
            die "Pending marker unavailable during cleanup"

        rm -- "$PENDING" ||
            die "Unable to remove pending marker"

        sync -f "$STATE_DIR" ||
            die "Server boot verified but pending cleanup persistence failed"

        operation_event info boot_verified
        operation_event info pending_cleared

        log "SUCCESS - Server powered on"
        exit 0
    fi

    sleep "$POLL_INTERVAL"
done

die "Boot verification timed out - pending marker retained"

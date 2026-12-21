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

mountpoint -q /boot ||
    die "Boot storage unavailable"

[[ -f "$CONFIG" && -r "$CONFIG" && ! -L "$CONFIG" ]] ||
    die "KVM configuration unavailable"

[[ -d "$STATE_DIR" && ! -L "$STATE_DIR" &&
   -r "$STATE_DIR" && -w "$STATE_DIR" && -x "$STATE_DIR" ]] ||
    die "Persistent state directory unavailable"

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

[[ -f "$RUNTIME/power-enabled" && ! -L "$RUNTIME/power-enabled" ]] ||
    die "Power management disabled"

/usr/bin/php -d auto_prepend_file= \
    "$(dirname -- "${BASH_SOURCE[0]}")/validate-power-settings.php" ||
    die "Persistent power management setting disabled or invalid"

[[ ! -e "$PENDING" && ! -L "$PENDING" ]] ||
    die "Unresolved power operation exists"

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

[[ -f "$RUNTIME/power-enabled" && ! -L "$RUNTIME/power-enabled" ]] ||
    die "Power management disabled"

/usr/bin/php -d auto_prepend_file= \
    "$(dirname -- "${BASH_SOURCE[0]}")/validate-power-settings.php" ||
    die "Persistent power management setting disabled or invalid"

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

sync -f "$PENDING" ||
    die "Unable to persist pending operation"

# Revalidate critical preconditions after persistent storage sync.
mountpoint -q /boot ||
    die "Boot storage unavailable before power command"

[[ -d "$STATE_DIR" && ! -L "$STATE_DIR" &&
   -r "$STATE_DIR" && -w "$STATE_DIR" && -x "$STATE_DIR" ]] ||
    die "Persistent state directory unavailable before power command"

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
    die "Network precondition changed before power command"

kvm_verify_port "$PORT" "$PORT_ID" ||
    die "KVM port changed before power command"

[[ -f "$RUNTIME/power-enabled" && ! -L "$RUNTIME/power-enabled" ]] ||
    die "Power management disabled before power command"

/usr/bin/php -d auto_prepend_file= \
    "$(dirname -- "${BASH_SOURCE[0]}")/validate-power-settings.php" ||
    die "Persistent power management setting disabled or invalid"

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

        log "SUCCESS - Server powered on"
        exit 0
    fi

    sleep "$POLL_INTERVAL"
done

die "Boot verification timed out - pending marker retained"

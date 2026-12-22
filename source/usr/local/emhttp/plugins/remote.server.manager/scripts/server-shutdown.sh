#!/bin/bash

# Shut a server down cleanly over SSH and wait until it is offline.
# There is no forced power-off and the command is never repeated.

set -euo pipefail
umask 077

RUNTIME="/run/remote-server-manager"
OFFLINE_CHECKS=3

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SERVER_ID="${1:-}"

[[ $# -eq 1 ]] || exit 64
[[ "$SERVER_ID" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] || exit 64

source "$SCRIPT_DIR/syslog.sh"
source "$SCRIPT_DIR/preconditions.sh"
source "$SCRIPT_DIR/shutdown-ssh.sh"

operation_event() {
    rsm_syslog "$1" "${RSM_JOB_ID:-}" "$SERVER_ID" "$2"
}

log() {
    printf '[%s] %s\n' "$(date '+%F %T')" "$*"
}

die() {
    log "ERROR - $*" >&2
    operation_event err operation_failed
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

install -d -m 700 "$RUNTIME"

# Reuse the inherited worker lock when launched asynchronously.
if [[ -e "/proc/$$/fd/9" ]] &&
   [[ "/proc/$$/fd/9" -ef "$RUNTIME/worker.lock" ]]; then
    exec 8>&9
else
    exec 8>"$RUNTIME/worker.lock"
fi

flock -n 8 || exit 75

rsm_check_storage && rsm_check_power && rsm_check_no_pending ||
    die "$RSM_REASON"

PROFILE=$(
    /usr/bin/php -d auto_prepend_file= \
        "$SCRIPT_DIR/shutdown-profile.php" "$SERVER_ID"
) || die "Shutdown profile validation failed"

TARGET_IP=$(jq -er '.management_ip' <<< "$PROFILE")
SSH_PORT=$(jq -er '.ssh_port' <<< "$PROFILE")
SHUTDOWN_TIMEOUT=$(jq -er '.shutdown_timeout' <<< "$PROFILE")
POLL_INTERVAL=$(jq -er '.poll_interval' <<< "$PROFILE")

trap rsm_shutdown_close_key EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

log "Server: $SERVER_ID"
log "Management IP: $TARGET_IP"

NETWORK=$(network_status)

[[ "$NETWORK" == "ONLINE" ]] ||
    die "Shutdown refused - network status: $NETWORK"

rsm_shutdown_open_key "$RUNTIME" ||
    die "SSH access not set up - use Shutdown Setup"

log "Checking SSH access"
operation_event info ssh_check

ANSWER=$(rsm_shutdown_ssh "$SERVER_ID" "$TARGET_IP" "$SSH_PORT" check) &&
    grep -Fxq rsm-ready <<< "$ANSWER" ||
    die "SSH check failed - no shutdown command sent"

# Power management may have been disabled in the meantime.
rsm_check_power ||
    die "$RSM_REASON - no shutdown command sent"

log "Sending shutdown command"
operation_event info shutdown_command

RC=0
ANSWER=$(rsm_shutdown_ssh "$SERVER_ID" "$TARGET_IP" "$SSH_PORT" shutdown) ||
    RC=$?

if (( RC == 0 )) && grep -Fxq rsm-accepted <<< "$ANSWER"; then
    log "Shutdown command accepted"
    operation_event info shutdown_accepted
elif (( RC == 255 || RC == 124 || RC == 137 )); then
    # The server may already be closing connections.
    log "WARNING - Connection lost, waiting to see if the server goes offline"
    operation_event warning shutdown_unconfirmed
else
    die "Server refused the shutdown command (exit code $RC)"
fi

log "Waiting for the server to go offline (up to $SHUTDOWN_TIMEOUT s)"

DEADLINE=$(( SECONDS + SHUTDOWN_TIMEOUT ))
OFFLINE=0
PREVIOUS=""

while (( SECONDS < DEADLINE )); do
    NETWORK=$(network_status)

    if [[ "$NETWORK" != "$PREVIOUS" ]]; then
        log "Network: $NETWORK"
        PREVIOUS="$NETWORK"
    fi

    if [[ "$NETWORK" == "UNREACHABLE" ]]; then
        OFFLINE=$(( OFFLINE + 1 ))
    else
        OFFLINE=0
    fi

    if (( OFFLINE >= OFFLINE_CHECKS )); then
        operation_event info server_offline
        log "SUCCESS - Server no longer answers on the network"
        exit 0
    fi

    sleep "$POLL_INTERVAL"
done

die "Server not confirmed offline after $SHUTDOWN_TIMEOUT s. Nothing was forced, check the server"

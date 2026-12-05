#!/bin/bash

set -euo pipefail
umask 077

BASE="/mnt/cache/.kvm"
CONFIG="$BASE/credentials.conf"
LOCK="/var/lock/unraid2-control.lock"
START_PENDING="$BASE/unraid2-start.pending"
STOP_PENDING="$BASE/unraid2-stop.pending"

SSH_KEY="$BASE/unraid2_shutdown_ed25519"
KNOWN_HOSTS="$BASE/known_hosts"

TOKEN=""
AUTH_FILE=""
SHUTDOWN_TIMEOUT=300
EXPECTED_KVM_PORT=2
EXPECTED_KVM_PORT_ID="1.3"

log() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

die() {
    log "ERROR - $*"
    exit 1
}

ACTION="${1:-status}"

case "$ACTION" in
    start|stop|status) ;;
    *) die "Usage: $0 {start|stop|status}" ;;
esac

mountpoint -q /mnt/cache ||
    die "Cache pool is not mounted"

[[ -r "$CONFIG" ]] ||
    die "Configuration not accessible"

source "$CONFIG"

exec 9>"$LOCK"
flock -n 9 ||
    die "Another operation is already running"

CURL=(
    curl
    --silent
    --show-error
    --fail
    --connect-timeout 5
    --max-time 10
)

api() {
    "${CURL[@]}" \
        --header "@$AUTH_FILE" \
        "$@"
}

cleanup() {
    if [[ -n "$TOKEN" && -s "$AUTH_FILE" ]]; then
        if api -X POST "$KVM_URL/api/auth/logout" |
            jq -e '.ok == true' >/dev/null; then
            log "OK - API session closed"
        else
            log "WARNING - API logout failed"
        fi
    fi

    if [[ -n "$AUTH_FILE" ]]; then
        rm -f "$AUTH_FILE"
    fi
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

login() {
    log "Authenticating with KVM"

    AUTH_FILE=$(mktemp /var/tmp/unraid2-auth.XXXXXX)

    TOKEN=$(
        printf '%s' "$KVM_PASSWORD" |
        "${CURL[@]}" \
            --form-string "user=$KVM_USER" \
            --form 'passwd=<-' \
            "$KVM_URL/api/auth/login" |
        jq -er '
            select(.ok == true) |
            .result.token |
            select(type == "string" and length > 0)
        '
    ) || die "Authentication failed"

    unset KVM_PASSWORD

    printf 'token: %s\nCookie: auth_token=%s\n' \
        "$TOKEN" "$TOKEN" > "$AUTH_FILE"

    log "OK - Authentication successful"
}

verify_kvm_port() {
    local SWITCH_STATE
    local ACTIVE_PORT
    local ACTIVE_ID

    SWITCH_STATE=$(api "$KVM_URL/api/switch") ||
        die "Unable to determine active KVM port"

    jq -e '
        .ok == true and
        (.result.summary.active_port | type == "number") and
        (.result.summary.active_id | type == "string") and
        .result.summary.synced == true
    ' <<< "$SWITCH_STATE" >/dev/null ||
        die "Invalid or unsynchronized KVM switch state"

    ACTIVE_PORT=$(jq -r '.result.summary.active_port' <<< "$SWITCH_STATE")
    ACTIVE_ID=$(jq -r '.result.summary.active_id' <<< "$SWITCH_STATE")

    if [[ "$ACTIVE_PORT" != "$EXPECTED_KVM_PORT" ||
          "$ACTIVE_ID" != "$EXPECTED_KVM_PORT_ID" ]]; then
        die "KVM port mismatch - expected index $EXPECTED_KVM_PORT ($EXPECTED_KVM_PORT_ID), actual index $ACTIVE_PORT ($ACTIVE_ID)"
    fi
}

get_state() {
    verify_kvm_port

    STATE=$(api "$KVM_URL/api/atx") || return 1

    verify_kvm_port

    jq -e '
        .ok == true and
        (.result.enabled | type == "boolean") and
        (.result.busy | type == "boolean") and
        (.result.power == "on" or .result.power == "off")
    ' <<< "$STATE" >/dev/null || return 1

    POWER=$(jq -r '.result.power' <<< "$STATE")
    ENABLED=$(jq -r '.result.enabled' <<< "$STATE")
    BUSY=$(jq -r '.result.busy' <<< "$STATE")
}

network_online() {
    ping -c 1 -W 2 "$TARGET_IP" >/dev/null 2>&1
}

show_status() {
    get_state || die "Unable to determine ATX state"

    log "ATX Enabled: $ENABLED"
    log "ATX Busy:    $BUSY"
    log "Power State: $POWER"

    if network_online; then
        log "Network:     ONLINE"
    else
        log "Network:     OFFLINE"
    fi

    if [[ -e "$START_PENDING" ]]; then
        log "WARNING - Previous start operation pending"
    fi

    if [[ -e "$STOP_PENDING" ]]; then
        log "WARNING - Previous shutdown operation pending"
    fi
}

start_server() {
    [[ ! -e "$BASE/server-start.pending" ]] ||
        die "Unresolved server start operation"

    get_state || die "Unable to determine ATX state"

    [[ "$ENABLED" == "true" ]] ||
        die "ATX control unavailable"

    [[ "$BUSY" == "false" ]] ||
        die "ATX controller is busy"

    [[ ! -e "$STOP_PENDING" ]] ||
        die "Previous shutdown pending - verify server manually"

    if [[ "$POWER" == "on" ]]; then
        if network_online; then
            rm -f "$START_PENDING"
            log "OK - Unraid2 is already online"
        else
            die "Unraid2 is powered on but not reachable"
        fi
        return 0
    fi

    [[ ! -e "$START_PENDING" ]] ||
        die "Previous start pending - verify server manually"

    if network_online; then
        die "Network online despite ATX reporting off"
    fi

    log "Power State: OFF"
    log "Sending ATX Power Short Press"

    verify_kvm_port

    date -Is > "$START_PENDING"
    sync

    verify_kvm_port

    api -X POST "$KVM_URL/api/atx/click?button=power" |
        jq -e '.ok == true' >/dev/null ||
        die "Power command failed or result uncertain"

    log "OK - Power command accepted"
    log "Waiting for Unraid2 to boot"

    DEADLINE=$((SECONDS + BOOT_TIMEOUT))

    while (( SECONDS < DEADLINE )); do
        sleep "$POLL_INTERVAL"

        if get_state; then
            log "Power: $POWER | ATX Enabled: $ENABLED"

            if [[ "$POWER" == "on" ]] &&
               [[ "$ENABLED" == "true" ]] &&
               network_online; then

                rm -f "$START_PENDING"
                log "SUCCESS - Unraid2 is online"
                return 0
            fi
        else
            log "Waiting for ATX controller"
        fi
    done

    die "Boot timeout - verify server manually"
}

stop_server() {
    [[ ! -e "$BASE/server-start.pending" ]] ||
        die "Unresolved server start operation"

    get_state || die "Unable to determine ATX state"

    [[ "$ENABLED" == "true" ]] ||
        die "ATX control unavailable"

    [[ "$BUSY" == "false" ]] ||
        die "ATX controller is busy"

    [[ ! -e "$START_PENDING" ]] ||
        die "Previous start pending - verify server manually"

    if [[ "$POWER" == "off" ]]; then
        if network_online; then
            die "Network online despite ATX reporting off"
        fi

        rm -f "$STOP_PENDING"
        log "OK - Unraid2 is already powered off"
        return 0
    fi

    [[ ! -e "$STOP_PENDING" ]] ||
        die "Previous shutdown pending - verify server manually"

    network_online ||
        die "Unraid2 is powered on but not reachable"

    [[ -r "$SSH_KEY" ]] ||
        die "SSH private key not accessible"

    [[ -r "$KNOWN_HOSTS" ]] ||
        die "Known hosts file not accessible"

    log "Sending graceful shutdown via SSH"

    verify_kvm_port

    date -Is > "$STOP_PENDING"
    sync

    verify_kvm_port

    if ssh \
        -i "$SSH_KEY" \
        -o IdentitiesOnly=yes \
        -o BatchMode=yes \
        -o StrictHostKeyChecking=yes \
        -o UserKnownHostsFile="$KNOWN_HOSTS" \
        -o HostKeyAlgorithms=ssh-ed25519 \
        -o ConnectTimeout=5 \
        -o ServerAliveInterval=5 \
        -o ServerAliveCountMax=2 \
        -T -n "root@$TARGET_IP" shutdown; then

        log "OK - SSH command completed"
    else
        log "WARNING - SSH disconnected or command failed"
        log "Verifying actual power state"
    fi

    log "Waiting for Unraid2 to shut down"

    DEADLINE=$((SECONDS + SHUTDOWN_TIMEOUT))
    OFF_CONFIRMATIONS=0
    REQUIRED_CONFIRMATIONS=3

    while (( SECONDS < DEADLINE )); do
        sleep "$POLL_INTERVAL"

        if get_state; then
            log "Power: $POWER | ATX Enabled: $ENABLED"

            if [[ "$POWER" == "off" ]] &&
               [[ "$ENABLED" == "true" ]] &&
               [[ "$BUSY" == "false" ]] &&
               ! network_online; then

                OFF_CONFIRMATIONS=$((OFF_CONFIRMATIONS + 1))
                log "Shutdown confirmation: $OFF_CONFIRMATIONS/$REQUIRED_CONFIRMATIONS"

                if (( OFF_CONFIRMATIONS >= REQUIRED_CONFIRMATIONS )); then
                    rm -f "$STOP_PENDING"
                    log "SUCCESS - Unraid2 is powered off"
                    return 0
                fi
            else
                OFF_CONFIRMATIONS=0
            fi
        else
            OFF_CONFIRMATIONS=0
            log "Waiting for ATX controller"
        fi
    done

    die "Shutdown timeout - verify server manually"
}

login
verify_kvm_port
log "OK - KVM port verified: $EXPECTED_KVM_PORT_ID"

case "$ACTION" in
    start)  start_server ;;
    stop)   stop_server ;;
    status) show_status ;;
esac

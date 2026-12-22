#!/bin/bash

# GL.iNet KVM Provider
# The caller must hold the shared KVM management lock.
#
# Sessions are cached in RAM (tmpfs) and reused for up to
# KVM_SESSION_MAX_AGE seconds, so status polling does not log in to
# the KVM on every request. A cached session is validated with a
# read-only request before use; if the KVM rejects it, a new login
# follows. Power commands are never retried.

KVM_AUTH_FILE=""
KVM_SESSION_DIR="${KVM_SESSION_DIR:-/run/remote-server-manager}"
KVM_SESSION_MAX_AGE="${KVM_SESSION_MAX_AGE:-3600}"
KVM_SESSION_REUSED=0

KVM_CURL=(
    curl
    -q
    --retry 0
    --silent
    --show-error
    --fail
    --connect-timeout 5
    --max-time 10
)

# Run curl with the TLS policy: certificates must be trusted by the
# system, or match the pinned public key. curl also checks the pin with
# --insecure, which only skips the CA and host name checks.
kvm_curl() {
    local TLS=()

    if [[ -n "${KVM_PINNED_KEY:-}" ]]; then
        [[ "$KVM_PINNED_KEY" == sha256//* ]] || return 1
        TLS=(--insecure --pinnedpubkey "$KVM_PINNED_KEY")
    fi

    "${KVM_CURL[@]}" "${TLS[@]}" "$@"
}

kvm_error() {
    printf 'ERROR - KVM: %s\n' "$*" >&2
}

kvm_api() {
    [[ -n "$KVM_AUTH_FILE" ]] &&
    [[ -s "$KVM_AUTH_FILE" ]] || {
        kvm_error "No authenticated session"
        return 1
    }

    kvm_curl \
        --header "@$KVM_AUTH_FILE" \
        "$@"
}

# Session file for the current KVM URL and user.
kvm_session_file() {
    local KEY

    KEY=$(printf '%s\n%s\n' "$KVM_URL" "$KVM_USER" |
        sha256sum) || return 1

    printf '%s/kvm-session.%s\n' "$KVM_SESSION_DIR" "${KEY%% *}"
}

kvm_session_usable() {
    local FILE="$1"
    local AGE

    [[ -f "$FILE" && ! -L "$FILE" && -s "$FILE" && -O "$FILE" ]] ||
        return 1

    AGE=$(( $(date +%s) - $(stat -c %Y -- "$FILE") ))

    (( AGE >= 0 && AGE < KVM_SESSION_MAX_AGE ))
}

kvm_login() {
    local TOKEN
    local SESSION
    local TEMP
    local OLD

    [[ -z "$KVM_AUTH_FILE" ]] || {
        kvm_error "Session already initialized"
        return 1
    }

    [[ -n "${KVM_URL:-}" &&
       -n "${KVM_USER:-}" &&
       -n "${KVM_PASSWORD:-}" ]] || {
        kvm_error "Missing credentials"
        return 1
    }

    [[ "$KVM_URL" == https://* ]] || {
        kvm_error "HTTPS required"
        return 1
    }

    install -d -m 700 "$KVM_SESSION_DIR" || return 1

    SESSION=$(kvm_session_file) || return 1
    KVM_SESSION_REUSED=0

    # Reuse a cached session after a read-only validation request.
    if kvm_session_usable "$SESSION"; then
        KVM_AUTH_FILE="$SESSION"

        if kvm_get_switch_state >/dev/null 2>&1; then
            KVM_SESSION_REUSED=1
            unset KVM_PASSWORD
            return 0
        fi

        KVM_AUTH_FILE=""
    fi

    rm -f -- "$SESSION"

    if ! TOKEN=$(
        printf '%s' "$KVM_PASSWORD" |
            kvm_curl \
                --form-string "user=$KVM_USER" \
                --form 'passwd=<-' \
                "$KVM_URL/api/auth/login" |
            jq -er '
                select(.ok == true) |
                .result.token |
                select(type == "string" and length > 0)
            '
    ); then
        kvm_error "Authentication failed"
        return 1
    fi

    TEMP=$(mktemp "$KVM_SESSION_DIR/.kvm-session.XXXXXX") ||
        return 1

    if ! printf 'token: %s\nCookie: auth_token=%s\n' \
            "$TOKEN" "$TOKEN" > "$TEMP" ||
       ! chmod 600 "$TEMP" ||
       ! mv -f -- "$TEMP" "$SESSION"; then
        rm -f -- "$TEMP"
        return 1
    fi

    # Drop sessions cached for other URLs or users.
    for OLD in "$KVM_SESSION_DIR"/kvm-session.*; do
        [[ "$OLD" == "$SESSION" ]] || rm -f -- "$OLD"
    done

    KVM_AUTH_FILE="$SESSION"

    unset KVM_PASSWORD
    unset TOKEN
}

# Release the session for this process. The cached session stays
# valid for the next request.
kvm_logout() {
    KVM_AUTH_FILE=""
    return 0
}

# Log out at the KVM and remove the cached session.
kvm_end_session() {
    local RC=0

    [[ -n "$KVM_AUTH_FILE" ]] || return 0

    if [[ -s "$KVM_AUTH_FILE" ]]; then
        kvm_api -X POST "$KVM_URL/api/auth/logout" |
            jq -e '.ok == true' >/dev/null || RC=1
    fi

    rm -f -- "$KVM_AUTH_FILE" || RC=1
    KVM_AUTH_FILE=""

    return "$RC"
}

kvm_get_switch_state() {
    local STATE

    STATE=$(kvm_api "$KVM_URL/api/switch") ||
        return 1

    jq -e '
        .ok == true and
        (.result.summary.active_port | type == "number") and
        (.result.summary.active_id | type == "string") and
        (.result.summary.synced | type == "boolean") and
        (.result.model.ports | type == "array")
    ' <<< "$STATE" >/dev/null || {
        kvm_error "Invalid switch response"
        return 1
    }

    printf '%s\n' "$STATE"
}

kvm_get_ports() {
    local STATE

    STATE=$(kvm_get_switch_state) || return 1

    jq '
        .result as $r |
        [
            $r.model.ports[] |
            {
                index: .channel,
                id: .id,
                name: .name,
                active: (.channel == $r.summary.active_port),
                video_connected: $r.video.links[.channel],
                usb_connected: $r.usb_otg.links[.channel]
            }
        ]
    ' <<< "$STATE"
}

kvm_get_active_port() {
    local STATE

    STATE=$(kvm_get_switch_state) || return 1

    jq '.result.summary' <<< "$STATE"
}

kvm_verify_port() {
    local PORT="${1:?Port index required}"
    local ID="${2:?Port ID required}"
    local STATE

    [[ "$PORT" =~ ^(0|[1-9][0-9]*)$ ]] ||
        return 1

    STATE=$(kvm_get_switch_state) || return 1

    jq -e \
        --argjson port "$PORT" \
        --arg id "$ID" '
        .result.summary.active_port == $port and
        .result.summary.active_id == $id and
        .result.summary.synced == true
    ' <<< "$STATE" >/dev/null || {
        kvm_error "Port mismatch or switch not synchronized"
        return 1
    }
}

kvm_switch_port() {
    local PORT="${1:?Port index required}"
    local ID="${2:?Port ID required}"
    local STATE
    local ATTEMPT

    [[ "$PORT" =~ ^(0|[1-9][0-9]*)$ ]] ||
        return 1

    STATE=$(kvm_get_switch_state) || return 1

    jq -e \
        --argjson port "$PORT" \
        --arg id "$ID" '
        any(.result.model.ports[];
            .channel == $port and .id == $id)
    ' <<< "$STATE" >/dev/null || {
        kvm_error "Unknown KVM port"
        return 1
    }

    if jq -e \
        --argjson port "$PORT" \
        --arg id "$ID" '
        .result.summary.active_port == $port and
        .result.summary.active_id == $id and
        .result.summary.synced == true
    ' <<< "$STATE" >/dev/null; then
        return 0
    fi

    kvm_api -X POST \
        "$KVM_URL/api/switch/set_active?port=$PORT" |
        jq -e '.ok == true' >/dev/null ||
        return 1

    for ATTEMPT in {1..15}; do
        sleep 2

        if kvm_verify_port "$PORT" "$ID" 2>/dev/null; then
            return 0
        fi
    done

    kvm_error "Port switch verification timed out"
    return 1
}

kvm_get_atx_state() {
    local PORT="${1:?Port index required}"
    local ID="${2:?Port ID required}"
    local STATE

    kvm_verify_port "$PORT" "$ID" || return 1

    STATE=$(kvm_api "$KVM_URL/api/atx") ||
        return 1

    kvm_verify_port "$PORT" "$ID" || return 1

    jq -e '
        .ok == true and
        (.result.enabled | type == "boolean") and
        (.result.busy | type == "boolean") and
        (.result.power == "on" or .result.power == "off")
    ' <<< "$STATE" >/dev/null || {
        kvm_error "Invalid ATX response"
        return 1
    }

    jq '.result' <<< "$STATE"
}

# Wait for the selected ATX board to become available.
kvm_wait_for_atx() {
    local PORT="${1:?Port index required}"
    local ID="${2:?Port ID required}"
    local STATE
    local ATTEMPT

    for ATTEMPT in {1..15}; do
        STATE=$(kvm_get_atx_state "$PORT" "$ID") ||
            return 1

        if jq -e '
            .enabled == true and .busy == false
        ' <<< "$STATE" >/dev/null; then
            printf '%s\n' "$STATE"
            return 0
        fi

        if (( ATTEMPT < 15 )); then
            sleep 1
        fi
    done

    kvm_error "ATX board readiness timed out"
    return 1
}

# Exit code of kvm_power_on when no power command was sent.
KVM_NOT_SENT=2

# Before the click, the ATX state must read "off" several times in a
# row. Reads are 0.4 s apart, so a blinking power LED (standby,
# around 1 Hz) shows up as "on" in between and the click is not sent.
# At most KVM_STABLE_MAX_READS reads (about 5 s) are made.
KVM_STABLE_READS="${KVM_STABLE_READS:-5}"
KVM_STABLE_MAX_READS="${KVM_STABLE_MAX_READS:-12}"
KVM_STABLE_INTERVAL="${KVM_STABLE_INTERVAL:-0.4}"

# Send one short power-button press to an offline server.
# The caller must hold the shared KVM management lock.
# External KVM port changes must not occur during this operation.
#
# Returns 0 when the command was accepted, KVM_NOT_SENT (2) when no
# command was sent, and 1 when a command was sent but its outcome is
# uncertain.
kvm_power_on() {
    local PORT="${1:?Port index required}"
    local ID="${2:?Port ID required}"
    local STATE=""
    local RESPONSE
    local STABLE=0
    local ATTEMPT=0

    while (( STABLE < KVM_STABLE_READS )); do
        if (( ATTEMPT >= KVM_STABLE_MAX_READS )); then
            kvm_error "Power-on preconditions not satisfied - no power command sent"
            kvm_error "Last ATX state: $(jq -c '{enabled, busy, power}' <<< "${STATE:-null}" 2>/dev/null || echo unavailable)"
            return "$KVM_NOT_SENT"
        fi

        (( ATTEMPT == 0 )) || sleep "$KVM_STABLE_INTERVAL"
        ATTEMPT=$((ATTEMPT + 1))

        STATE=$(kvm_get_atx_state "$PORT" "$ID") || {
            kvm_error "ATX state unavailable - no power command sent"
            return "$KVM_NOT_SENT"
        }

        if jq -e '
            .enabled == true and
            .busy == false and
            .power == "off"
        ' <<< "$STATE" >/dev/null; then
            STABLE=$((STABLE + 1))
        else
            STABLE=0
        fi
    done

    kvm_verify_port "$PORT" "$ID" || {
        kvm_error "KVM port changed - no power command sent"
        return "$KVM_NOT_SENT"
    }

    # Never retry this request automatically.
    if ! RESPONSE=$(kvm_api -X POST \
        "$KVM_URL/api/atx/click?button=power"); then
        kvm_error "Power command outcome uncertain - do not retry"
        return 1
    fi

    if ! jq -e '.ok == true' \
        <<< "$RESPONSE" >/dev/null; then
        kvm_error "Power command not confirmed - do not retry"
        return 1
    fi

    if ! kvm_verify_port "$PORT" "$ID"; then
        kvm_error "Port changed after power command - do not retry"
        return 1
    fi

    printf '%s\n' "OK - ATX power command accepted"
}

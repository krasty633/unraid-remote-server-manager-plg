#!/bin/bash

# Remote Server Manager - Native Syslog Integration
# Logging must never change the power operation result.

rsm_syslog() {
    local PRIORITY="${1:-}"
    local JOB="${2:-}"
    local SERVER="${3:-}"
    local EVENT="${4:-}"
    local CODE="${5:-}"
    local MESSAGE

    case "$PRIORITY" in
        info|warning|err) ;;
        *) return 0 ;;
    esac

    [[ "$JOB" =~ ^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$ ]] ||
        return 0

    [[ "$SERVER" =~ ^[a-z0-9][a-z0-9_-]{0,63}$ ]] ||
        return 0

    [[ "$EVENT" =~ ^[a-z][a-z0-9_]{0,63}$ ]] ||
        return 0

    MESSAGE="job=$JOB server=$SERVER event=$EVENT"

    if [[ -n "$CODE" ]]; then
        [[ "$CODE" =~ ^[0-9]{1,3}$ ]] || return 0
        MESSAGE+=" exit_code=$CODE"
    fi

    [[ -x /usr/bin/logger ]] || return 0
    [[ -x /usr/bin/timeout ]] || return 0

    {
    /usr/bin/timeout --kill-after=1s 2s \
        /usr/bin/logger \
        -t remote-server-manager \
        -p "user.$PRIORITY" \
        -- "$MESSAGE" \
        8>&- 9>&- </dev/null >/dev/null 2>&1 || true
    } 2>/dev/null

    return 0
}

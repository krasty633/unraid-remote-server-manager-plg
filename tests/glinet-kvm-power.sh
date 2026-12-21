#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

source "$REPO/source/usr/local/emhttp/plugins/remote.server.manager/scripts/providers/glinet-kvm.sh"

TEST=$(mktemp -d /tmp/rsm-kvm-power.XXXXXX)
trap 'rm -rf -- "$TEST"' EXIT

KVM_URL="https://mock-kvm.invalid"

export TEST

sleep() {
    return 0
}

kvm_api() {
    case "$*" in
        "$KVM_URL/api/switch")
            cat "$TEST/switch.json"
            ;;

        "$KVM_URL/api/atx")
            # Optional sequence of power states, one per read.
            if [[ -s "$TEST/atx-sequence" ]]; then
                set_atx true false "$(head -n1 "$TEST/atx-sequence")"
                sed -i '1d' "$TEST/atx-sequence"
            fi

            echo atx >> "$TEST/atx-reads"
            cat "$TEST/atx.json"
            ;;

        "-X POST $KVM_URL/api/atx/click?button=power")
            echo "click" >> "$TEST/clicks"

            case "${MOCK_CLICK_RESULT:-ok}" in
                ok)
                    echo '{"ok":true}'
                    ;;
                rejected)
                    echo '{"ok":false}'
                    ;;
                timeout)
                    return 28
                    ;;
                malformed)
                    echo 'invalid-json'
                    ;;
                portchange)
                    set_port 0 "1.1" true
                    echo '{"ok":true}'
                    ;;
            esac
            ;;

        *)
            echo "ERROR - Unexpected mock request" >&2
            return 1
            ;;
    esac
}

set_port() {
    jq -n \
        --argjson port "$1" \
        --arg id "$2" \
        --argjson synced "$3" '
        {
            ok:true,
            result:{
                summary:{
                    active_port:$port,
                    active_id:$id,
                    synced:$synced
                },
                model:{
                    ports:[
                        {channel:0,id:"1.1"},
                        {channel:2,id:"1.3"}
                    ]
                }
            }
        }
    ' > "$TEST/switch.json"
}

set_atx() {
    jq -n \
        --argjson enabled "$1" \
        --argjson busy "$2" \
        --arg power "$3" '
        {
            ok:true,
            result:{
                enabled:$enabled,
                busy:$busy,
                power:$power
            }
        }
    ' > "$TEST/atx.json"
}

reset_mock() {
    set_port 2 "1.3" true
    set_atx true false off
    : > "$TEST/clicks"
    : > "$TEST/atx-reads"
    rm -f "$TEST/atx-sequence"
    MOCK_CLICK_RESULT=ok
}

# Run a command and require an exact exit code.
expect_rc() {
    local EXPECTED="$1"
    local RC=0

    shift
    "$@" >/dev/null 2>"$TEST/stderr" || RC=$?

    if [[ "$RC" -ne "$EXPECTED" ]]; then
        echo "FAIL - Expected exit $EXPECTED, got $RC: $*"
        cat "$TEST/stderr"
        exit 1
    fi
}

assert_clicks() {
    local EXPECTED="$1"
    local ACTUAL

    ACTUAL=$(wc -l < "$TEST/clicks")

    if [[ "$ACTUAL" -ne "$EXPECTED" ]]; then
        echo "FAIL - Expected $EXPECTED clicks, got $ACTUAL"
        exit 1
    fi
}

expect_failure() {
    if "$@" >/dev/null 2>&1; then
        echo "FAIL - Unexpected success: $*"
        exit 1
    fi
}

reset_mock
kvm_wait_for_atx 2 "1.3" >/dev/null
assert_clicks 0
echo "PASS 01 - ATX board ready"

reset_mock
set_atx false false off
expect_failure kvm_wait_for_atx 2 "1.3"
assert_clicks 0
echo "PASS 02 - ATX readiness timeout"

reset_mock
kvm_power_on 2 "1.3" >/dev/null
assert_clicks 1
echo "PASS 03 - Exactly one power command"

reset_mock
set_atx true false on
expect_rc 2 kvm_power_on 2 "1.3"
assert_clicks 0
echo "PASS 04 - Already powered-on server protected (no command sent)"

reset_mock
set_atx false false off
expect_rc 2 kvm_power_on 2 "1.3"
assert_clicks 0
echo "PASS 05 - Disabled ATX board rejected (no command sent)"

reset_mock
set_atx true true off
expect_rc 2 kvm_power_on 2 "1.3"
assert_clicks 0
echo "PASS 06 - Busy ATX board rejected (no command sent)"

reset_mock
set_port 0 "1.1" true
expect_rc 2 kvm_power_on 2 "1.3"
assert_clicks 0
echo "PASS 07 - Wrong KVM port rejected (no command sent)"

reset_mock
set_port 2 "1.3" false
expect_rc 2 kvm_power_on 2 "1.3"
assert_clicks 0
echo "PASS 08 - Unsynchronized switch rejected (no command sent)"

reset_mock
set_atx true false unknown
expect_rc 2 kvm_power_on 2 "1.3"
assert_clicks 0
echo "PASS 09 - Invalid power state rejected (no command sent)"

reset_mock
MOCK_CLICK_RESULT=rejected
expect_rc 1 kvm_power_on 2 "1.3"
assert_clicks 1
echo "PASS 10 - Rejected command not retried"

reset_mock
MOCK_CLICK_RESULT=timeout
expect_rc 1 kvm_power_on 2 "1.3"
assert_clicks 1
echo "PASS 11 - Communication timeout not retried"

reset_mock
MOCK_CLICK_RESULT=malformed
expect_rc 1 kvm_power_on 2 "1.3"
assert_clicks 1
echo "PASS 12 - Invalid response not retried"

reset_mock
MOCK_CLICK_RESULT=portchange
expect_rc 1 kvm_power_on 2 "1.3"
assert_clicks 1
echo "PASS 13 - Post-command port change detected"

reset_mock
set_atx true false on
expect_rc 2 kvm_power_on 2 "1.3"
grep -Fq 'Last ATX state: {"enabled":true,"busy":false,"power":"on"}' "$TEST/stderr"
echo "PASS 14 - Last ATX state logged when no command is sent"

reset_mock
kvm_power_on 2 "1.3" >/dev/null
[[ "$(wc -l < "$TEST/atx-reads")" -eq 5 ]]
echo "PASS 15 - Five consecutive powered-off reads before the click"

reset_mock
printf '%s\n' on off off off off off > "$TEST/atx-sequence"
expect_rc 0 kvm_power_on 2 "1.3"
assert_clicks 1
echo "PASS 16 - Brief power-on reading followed by stable off is accepted"

reset_mock
printf '%s\n' off on off on off on off on off on off on off on > "$TEST/atx-sequence"
expect_rc 2 kvm_power_on 2 "1.3"
assert_clicks 0
echo "PASS 17 - Flickering power state never clicked"

reset_mock
printf '%s\n' off off off off on off off off off on off off off off on > "$TEST/atx-sequence"
expect_rc 2 kvm_power_on 2 "1.3"
assert_clicks 0
[[ "$(wc -l < "$TEST/atx-reads")" -eq 12 ]]
echo "PASS 18 - Wait limited to twelve reads"

echo
echo "SUCCESS - All 18 power provider tests passed"

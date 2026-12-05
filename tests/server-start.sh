#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/scripts"

TEST=$(mktemp -d /tmp/rsm-server-start.XXXXXX)
trap 'rm -rf -- "$TEST"' EXIT

export TEST

mkdir -p \
    "$TEST/cache" \
    "$TEST/runtime" \
    "$TEST/scripts/providers" \
    "$TEST/bin"

# Replace all production paths in the isolated worker.
sed \
    -e "s|/mnt/cache/.kvm|$TEST/cache|g" \
    -e "s|/var/lock/unraid2-control.lock|$TEST/management.lock|g" \
    -e "s|/run/remote-server-manager|$TEST/runtime|g" \
    -e "s|/usr/bin/php|$TEST/bin/php|g" \
    -e "s|/bin/ping|$TEST/bin/ping|g" \
    -e 's|mountpoint -q /mnt/cache|true|g' \
    "$SOURCE/server-start.sh" > "$TEST/scripts/server-start.sh"

touch "$TEST/cache/credentials.conf"

cat > "$TEST/bin/php" <<'MOCK'
#!/bin/bash

if [[ "${MOCK_PROFILE_FAIL:-0}" == 1 ]]; then
    exit 1
fi

echo '{
    "id":"test-server",
    "management_ip":"192.0.2.10",
    "port":2,
    "port_id":"1.3",
    "boot_timeout":2,
    "poll_interval":1
}'
MOCK

cat > "$TEST/bin/ping" <<'MOCK'
#!/bin/bash

case "$(cat "$TEST/network")" in
    ONLINE) exit 0 ;;
    UNREACHABLE) exit 1 ;;
    *) exit 2 ;;
esac
MOCK

cat > "$TEST/scripts/providers/glinet-kvm.sh" <<'MOCK'
kvm_login() {
    echo "login" >> "$TEST/events"
}

kvm_logout() {
    echo "logout" >> "$TEST/events"
}

kvm_switch_port() {
    echo "switch" >> "$TEST/events"
    [[ "${MOCK_SWITCH_FAIL:-0}" == 0 ]]
}

kvm_verify_port() {
    [[ "${MOCK_PORT_FAIL:-0}" == 0 ]]
}

kvm_wait_for_atx() {
    [[ "${MOCK_ATX_FAIL:-0}" == 0 ]] || return 1

    jq -n --arg power "$(cat "$TEST/power")" \
        '{enabled:true,busy:false,power:$power}'
}

kvm_get_atx_state() {
    [[ "${MOCK_STATUS_FAIL:-0}" == 0 ]] || return 1
    kvm_wait_for_atx
}

kvm_power_on() {
    [[ -s "$TEST/cache/server-start.pending" ]] || return 1

    echo "click" >> "$TEST/events"

    [[ "${MOCK_CLICK_FAIL:-0}" == 0 ]] || return 1

    if [[ "${MOCK_BOOT_TIMEOUT:-0}" == 0 ]]; then
        echo "on" > "$TEST/power"
        echo "ONLINE" > "$TEST/network"
    fi
}
MOCK

chmod 755 "$TEST/bin/php" "$TEST/bin/ping"

WORKER="$TEST/scripts/server-start.sh"
PENDING="$TEST/cache/server-start.pending"

reset_mock() {
    rm -f "$TEST/cache/"*.pending
    touch "$TEST/runtime/power-enabled"
    echo "off" > "$TEST/power"
    echo "UNREACHABLE" > "$TEST/network"
    : > "$TEST/events"

    unset MOCK_PROFILE_FAIL MOCK_SWITCH_FAIL
    unset MOCK_ATX_FAIL MOCK_PORT_FAIL
    unset MOCK_CLICK_FAIL MOCK_BOOT_TIMEOUT
    unset MOCK_STATUS_FAIL
}

run_worker() {
    bash "$WORKER" test-server > "$TEST/output" 2>&1
}

expect_failure() {
    if run_worker; then
        echo "FAIL - Unexpected worker success"
        cat "$TEST/output"
        exit 1
    fi
}

assert_clicks() {
    local EXPECTED="$1"
    local ACTUAL

    ACTUAL=$(grep -c '^click$' "$TEST/events" || true)

    [[ "$ACTUAL" == "$EXPECTED" ]] || {
        echo "FAIL - Expected $EXPECTED clicks, got $ACTUAL"
        cat "$TEST/output"
        exit 1
    }
}

reset_mock
run_worker
assert_clicks 1
[[ ! -e "$PENDING" ]]
grep -q '^logout$' "$TEST/events"
echo "PASS 01 - Successful boot and pending cleanup"

reset_mock
rm "$TEST/runtime/power-enabled"
expect_failure
assert_clicks 0
echo "PASS 02 - Safety switch enforced"

reset_mock
touch "$PENDING"
expect_failure
assert_clicks 0
echo "PASS 03 - Existing pending operation rejected"

reset_mock
touch "$TEST/cache/unraid2-start.pending"
expect_failure
assert_clicks 0
echo "PASS 04 - Legacy start pending protection"

reset_mock
touch "$TEST/cache/unraid2-stop.pending"
expect_failure
assert_clicks 0
echo "PASS 05 - Legacy shutdown pending protection"

reset_mock
echo "ONLINE" > "$TEST/network"
expect_failure
assert_clicks 0
echo "PASS 06 - Online server protected"

reset_mock
echo "UNKNOWN" > "$TEST/network"
expect_failure
assert_clicks 0
echo "PASS 07 - Unknown network status rejected"

reset_mock
echo "on" > "$TEST/power"
expect_failure
assert_clicks 0
echo "PASS 08 - Powered-on server protected"

reset_mock
export MOCK_PROFILE_FAIL=1
expect_failure
assert_clicks 0
echo "PASS 09 - Invalid start profile rejected"

reset_mock
export MOCK_SWITCH_FAIL=1
expect_failure
assert_clicks 0
echo "PASS 10 - Failed KVM switch rejected"

reset_mock
export MOCK_ATX_FAIL=1
expect_failure
assert_clicks 0
echo "PASS 11 - Unavailable ATX board rejected"

reset_mock
export MOCK_PORT_FAIL=1
expect_failure
assert_clicks 0
echo "PASS 12 - Port verification enforced"

reset_mock
export MOCK_CLICK_FAIL=1
expect_failure
assert_clicks 1
[[ -s "$PENDING" ]]
expect_failure
assert_clicks 1
echo "PASS 13 - Failed command retained and retry blocked"

reset_mock
export MOCK_BOOT_TIMEOUT=1
expect_failure
assert_clicks 1
[[ -s "$PENDING" ]]
echo "PASS 14 - Boot timeout retains pending marker"

reset_mock
export MOCK_STATUS_FAIL=1
expect_failure
assert_clicks 1
[[ -s "$PENDING" ]]
echo "PASS 15 - Post-command status failure retains marker"

reset_mock
(
    exec 7>"$TEST/runtime/worker.lock"
    flock -n 7
    expect_failure
    assert_clicks 0
)
echo "PASS 16 - Concurrent worker rejected"

reset_mock
(
    exec 7>"$TEST/management.lock"
    flock -n 7
    expect_failure
    assert_clicks 0
)
echo "PASS 17 - Concurrent KVM operation rejected"

echo

reset_mock
(
    exec 9>"$TEST/runtime/worker.lock"
    flock -n 9

    run_worker
    assert_clicks 1
    [[ ! -e "$PENDING" ]]
)
echo "PASS 18 - Inherited worker lock accepted"

reset_mock
(
    exec 7>"$TEST/runtime/worker.lock"
    flock -n 7

    exec 9>"$TEST/unrelated.lock"

    expect_failure
    assert_clicks 0
)
echo "PASS 19 - Unrelated descriptor cannot bypass worker lock"

echo
echo "SUCCESS - All 19 server start worker tests passed"

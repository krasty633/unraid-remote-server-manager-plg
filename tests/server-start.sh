#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/scripts"

TEST=$(mktemp -d /tmp/rsm-server-start.XXXXXX)
trap 'rm -rf -- "$TEST"' EXIT

export TEST

mkdir -p \
    "$TEST/persistent/secrets" \
    "$TEST/persistent/state" \
    "$TEST/runtime" \
    "$TEST/scripts/providers" \
    "$TEST/bin"

# Replace all production paths in the isolated worker.
for SCRIPT in server-start preconditions; do
    sed \
        -e "s|/boot/config/plugins/remote.server.manager|$TEST/persistent|g" \
        -e "s|/run/remote-server-manager|$TEST/runtime|g" \
        -e "s|/usr/bin/php|$TEST/bin/php|g" \
        -e "s|/bin/ping|$TEST/bin/ping|g" \
        -e 's|mountpoint -q /boot|mountpoint -q /|g' \
        "$SOURCE/$SCRIPT.sh" > "$TEST/scripts/$SCRIPT.sh"
done

mkdir -p "$TEST/include"

cp "$SOURCE/validate-power-settings.php" "$TEST/scripts/"
cp "$SOURCE/credentials.sh" "$TEST/scripts/"
cp "$SOURCE/../include/settings.php" "$TEST/include/"

sed -i \
    -e "s|/boot/config/plugins/remote.server.manager/settings.json|$TEST/persistent/settings.json|g" \
    -e "s|'/boot'|'/'|g" \
    "$TEST/include/settings.php"

touch "$TEST/persistent/secrets/credentials.conf"

cat > "$TEST/bin/php" <<'MOCK'
#!/bin/bash

case "${3:-}" in
    "$TEST/scripts/validate-power-settings.php")
        echo "settings-validation" >> "$TEST/events"
        exec /usr/bin/php "$@"
        ;;
    "$TEST/scripts/start-profile.php")
        ;;
    *)
        echo "ERROR - Unexpected PHP invocation" >&2
        exit 64
        ;;
esac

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
    [[ "${MOCK_PORT_FAIL:-0}" == 0 &&
   ! -e "$TEST/port-changed" ]]
}

kvm_wait_for_atx() {
    [[ "${MOCK_ATX_FAIL:-0}" == 0 ]] || return 1

    if [[ "${MOCK_ATX_SETTINGS_CHANGE:-0}" == 1 ]]; then
        printf '%s\n' \
            '{"schema_version":1,"power_enabled":false}' \
            > "$TEST/persistent/settings.json"
    fi

    jq -n --arg power "$(cat "$TEST/power")" \
        '{enabled:true,busy:false,power:$power}'
}

kvm_get_atx_state() {
    [[ "${MOCK_STATUS_FAIL:-0}" == 0 ]] || return 1
    kvm_wait_for_atx
}

kvm_power_on() {
    [[ -s "$TEST/persistent/state/server-start.pending" ]] || return 1

    # The provider found the server not ready and sent nothing.
    [[ "${MOCK_NOT_READY:-0}" == 0 ]] || return 2

    echo "click" >> "$TEST/events"

if [[ "${MOCK_BOOT_LOSS_AFTER_CLICK:-0}" == 1 ]]; then
    touch "$TEST/boot-unavailable"
fi

if [[ "${MOCK_PORT_CHANGE_AFTER_CLICK:-0}" == 1 ]]; then
    touch "$TEST/port-changed"
fi

    [[ "${MOCK_CLICK_FAIL:-0}" == 0 ]] || return 1

    if [[ "${MOCK_BOOT_TIMEOUT:-0}" == 0 ]]; then
        echo "on" > "$TEST/power"
        echo "ONLINE" > "$TEST/network"
    fi
}
MOCK

cat > "$TEST/bin/mountpoint" <<'MOCK'
#!/bin/bash

[[ "${1:-}" == "-q" ]] || exit 1
shift

if [[ "${1:-}" == "--" ]]; then
    shift
fi

[[ "$#" -eq 1 && "$1" == "/" ]] || exit 1

[[ ! -e "$TEST/boot-unavailable" ]]
MOCK

cat > "$TEST/bin/sync" <<'MOCK'
#!/bin/bash
echo "sync" >> "$TEST/events"

if [[ "${MOCK_CLEANUP_SYNC_FAIL:-0}" == 1 &&
      "${2:-}" == "$TEST/persistent/state" ]]; then
    exit 1
fi
[[ "${MOCK_SYNC_FAIL:-0}" == 0 ]] || exit 1

case "${MOCK_SYNC_CHANGE:-none}" in
    settings)
        printf '%s\n' \
            '{"schema_version":1,"power_enabled":false}' \
            > "$TEST/persistent/settings.json"
        ;;
    boot)
        touch "$TEST/boot-unavailable"
        ;;
    state)
        mv "$TEST/persistent/state" \
            "$TEST/persistent/state.offline"
        ;;
    safety)
        rm -f "$TEST/runtime/power-enabled"
        ;;
    port)
        touch "$TEST/port-changed"
        ;;
    network)
        echo "ONLINE" > "$TEST/network"
        ;;
    marker)
        printf 'invalid-json\n' \
            > "$TEST/persistent/state/server-start.pending"
        ;;
esac

exit 0
MOCK

chmod 755 "$TEST/bin/"*
export PATH="$TEST/bin:$PATH"

[[ "$(command -v sync)" == "$TEST/bin/sync" ]]
[[ "$(command -v mountpoint)" == "$TEST/bin/mountpoint" ]]

WORKER="$TEST/scripts/server-start.sh"
PENDING="$TEST/persistent/state/server-start.pending"

cat > "$TEST/scripts/syslog.sh" <<'MOCK'
rsm_syslog() {
    printf "%s|%s|%s|%s\n" "$1" "$2" "$3" "$4" >> "$TEST/syslog-events"
}
MOCK

echo "=== Isolation Validation ==="

grep -Fxq "PERSISTENT=\"$TEST/persistent\"" "$WORKER"
grep -Fxq "RUNTIME=\"$TEST/runtime\"" "$WORKER"
grep -Fxq "LOCK=\"$TEST/runtime/management.lock\"" "$WORKER"

grep -Fq "$TEST/bin/php" "$WORKER"
grep -Fq "$TEST/bin/ping" "$WORKER"

if grep -En \
    '/mnt/cache|/mnt/remotes|/boot/config|/run/remote-server-manager|/var/lock/unraid2-control.lock|/usr/local/emhttp/plugins/remote.server.manager' \
    "$WORKER" \
    "$TEST/scripts/preconditions.sh" \
    "$TEST/include/settings.php" \
    "$TEST/scripts/validate-power-settings.php"
then
    echo "FAIL - Production path detected"
    exit 1
fi

bash -n "$WORKER"

grep -Fq "$TEST/persistent/settings.json" \
    "$TEST/include/settings.php"

grep -Fq "string \$mountpoint = '/'" \
    "$TEST/include/settings.php"

grep -Fxq "require_once __DIR__ . '/../include/settings.php';" \
    "$TEST/scripts/validate-power-settings.php"

# Power settings are checked at three checkpoints via preconditions.sh.
grep -Fq "$TEST/bin/php" "$TEST/scripts/preconditions.sh"
[[ "$(grep -c 'rsm_check_power' "$WORKER")" -eq 3 ]]

/usr/bin/php -d auto_prepend_file= -l "$TEST/include/settings.php"
/usr/bin/php -d auto_prepend_file= -l "$TEST/scripts/validate-power-settings.php"

echo "PASS - Isolated worker environment verified"

reset_mock() {
    rm -f "$TEST/persistent/state/"*.pending

    rm -f -- "$TEST/persistent/settings.json"

    printf '%s\n' \
        '{"schema_version":1,"power_enabled":true}' \
        > "$TEST/persistent/settings.json"

    unset MOCK_ATX_SETTINGS_CHANGE
    touch "$TEST/runtime/power-enabled"
    echo "off" > "$TEST/power"
    echo "UNREACHABLE" > "$TEST/network"
    : > "$TEST/events"
    : > "$TEST/syslog-events"

    unset MOCK_PROFILE_FAIL MOCK_SWITCH_FAIL
    unset MOCK_ATX_FAIL MOCK_PORT_FAIL
    unset MOCK_CLICK_FAIL MOCK_BOOT_TIMEOUT
    unset MOCK_STATUS_FAIL MOCK_SYNC_FAIL
    unset MOCK_SYNC_CHANGE MOCK_PORT_CHANGE_AFTER_CLICK

    rm -f "$TEST/port-changed" "$TEST/boot-unavailable"

    unset MOCK_BOOT_LOSS_AFTER_CLICK
    unset MOCK_CLEANUP_SYNC_FAIL
}

run_worker() {
    RSM_JOB_ID="c6111f4e-509a-40ad-8d4f-0d2ead4e71a6" \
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
ln -s nonexistent "$PENDING"
expect_failure
assert_clicks 0
echo "PASS 04 - Dangling pending marker rejected"

reset_mock
rmdir "$TEST/persistent/state"
expect_failure
assert_clicks 0
mkdir "$TEST/persistent/state"
echo "PASS 05 - Missing persistent state rejected"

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
    exec 7>"$TEST/runtime/management.lock"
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
reset_mock
mv "$TEST/persistent/state" "$TEST/persistent/state.real"
ln -s "$TEST/persistent/state.real" "$TEST/persistent/state"
expect_failure
assert_clicks 0
rm "$TEST/persistent/state"
mv "$TEST/persistent/state.real" "$TEST/persistent/state"
echo "PASS 20 - Symlinked state directory rejected"

reset_mock
rm "$TEST/runtime/power-enabled"
ln -s nonexistent "$TEST/runtime/power-enabled"
expect_failure
assert_clicks 0
rm "$TEST/runtime/power-enabled"
echo "PASS 21 - Dangling safety switch rejected"

reset_mock
rm "$TEST/persistent/secrets/credentials.conf"
expect_failure
assert_clicks 0
touch "$TEST/persistent/secrets/credentials.conf"
echo "PASS 22 - Missing credentials rejected"

echo
reset_mock
export MOCK_SYNC_FAIL=1

expect_failure
assert_clicks 0

grep -Fxq 'sync' "$TEST/events"
grep -Fq 'Unable to persist pending operation' "$TEST/output"

[[ -s "$PENDING" ]]

unset MOCK_SYNC_FAIL

expect_failure
assert_clicks 0

echo "PASS 23 - Persistence failure prevents ATX click and retry"

reset_mock
export MOCK_SYNC_CHANGE=safety

expect_failure
assert_clicks 0
[[ ! -e "$PENDING" ]]

grep -Fq "Power management disabled before power command - no power command sent, pending operation released" \
    "$TEST/output"

echo "PASS 24 - Safety change during sync prevents power command, reservation released"

reset_mock
export MOCK_SYNC_CHANGE=port

expect_failure
assert_clicks 0
[[ ! -e "$PENDING" ]]

grep -Fq "KVM port changed before power command - no power command sent, pending operation released" \
    "$TEST/output"

echo "PASS 25 - Port change during sync prevents power command, reservation released"

reset_mock
export MOCK_SYNC_CHANGE=network

expect_failure
assert_clicks 0
[[ ! -e "$PENDING" ]]

grep -Fq "Network precondition changed before power command - no power command sent, pending operation released" \
    "$TEST/output"

echo "PASS 26 - Network change during sync prevents power command, reservation released"

reset_mock
export MOCK_SYNC_CHANGE=marker

expect_failure
assert_clicks 0
[[ -s "$PENDING" ]]

grep -Fq "Pending marker invalid before power command" \
    "$TEST/output"

echo "PASS 27 - Corrupted pending marker prevents power command"

reset_mock
export MOCK_PORT_CHANGE_AFTER_CLICK=1

expect_failure
assert_clicks 1
[[ -s "$PENDING" ]]

grep -Fq "Final port verification failed" "$TEST/output"

echo "PASS 28 - Port change after click retains pending marker"

echo
reset_mock
export MOCK_SYNC_CHANGE=boot

expect_failure
assert_clicks 0
[[ -s "$PENDING" ]]

grep -Fq "Boot storage unavailable before power command" \
    "$TEST/output"

echo "PASS 29 - Boot storage loss prevents power command"

reset_mock
export MOCK_SYNC_CHANGE=state

expect_failure
assert_clicks 0

[[ -s "$TEST/persistent/state.offline/server-start.pending" ]]

grep -Fq "Persistent state directory unavailable before power command" \
    "$TEST/output"

mv "$TEST/persistent/state.offline" \
    "$TEST/persistent/state"

echo "PASS 30 - State directory loss prevents power command"

reset_mock
export MOCK_BOOT_LOSS_AFTER_CLICK=1

expect_failure
assert_clicks 1
[[ -s "$PENDING" ]]

grep -Fq "Boot storage unavailable during pending cleanup" \
    "$TEST/output"

echo "PASS 31 - Boot storage loss prevents pending cleanup"

reset_mock
export MOCK_CLEANUP_SYNC_FAIL=1

expect_failure
assert_clicks 1

[[ ! -e "$PENDING" ]]
[[ "$(cat "$TEST/power")" == "on" ]]
[[ "$(cat "$TEST/network")" == "ONLINE" ]]

grep -Fq "Server boot verified but pending cleanup persistence failed" \
    "$TEST/output"

unset MOCK_CLEANUP_SYNC_FAIL

expect_failure
assert_clicks 1

grep -Fq "Start refused - network status: ONLINE" \
    "$TEST/output"

echo "PASS 32 - Cleanup sync failure reported and repeat click prevented"

echo
echo "=== Persistent Settings Checkpoints ==="

assert_validations() {
    local EXPECTED="$1"
    local ACTUAL

    ACTUAL=$(grep -c '^settings-validation$' "$TEST/events" || true)

    [[ "$ACTUAL" == "$EXPECTED" ]] || {
        echo "FAIL - Expected $EXPECTED settings validations, got $ACTUAL"
        cat "$TEST/output"
        exit 1
    }
}

assert_settings_failure() {
    expect_failure
    assert_clicks 0

    grep -Fq \
        'Persistent power management setting disabled or invalid' \
        "$TEST/output"

    [[ -f "$TEST/runtime/power-enabled" ]]
    [[ ! -L "$TEST/runtime/power-enabled" ]]
}

assert_initial_rejection() {
    assert_settings_failure
    assert_validations 1

    [[ ! -e "$PENDING" && ! -L "$PENDING" ]]

    if grep -Fxq 'login' "$TEST/events"; then
        echo "FAIL - KVM login attempted"
        exit 1
    fi
}

reset_mock

printf '%s\n' \
    '{"schema_version":1,"power_enabled":false}' \
    > "$TEST/persistent/settings.json"

assert_initial_rejection

echo "PASS 33 - Disabled settings rejected before KVM login"

reset_mock

rm -- "$TEST/persistent/settings.json"

assert_initial_rejection

echo "PASS 34 - Missing settings rejected before KVM login"

reset_mock

printf '%s\n' '{invalid' \
    > "$TEST/persistent/settings.json"

assert_initial_rejection

echo "PASS 35 - Invalid settings rejected before KVM login"

reset_mock

mv -- "$TEST/persistent/settings.json" \
    "$TEST/settings-target.json"

ln -s "$TEST/settings-target.json" \
    "$TEST/persistent/settings.json"

assert_initial_rejection

rm -- "$TEST/persistent/settings.json"
rm -- "$TEST/settings-target.json"

echo "PASS 36 - Settings symlink rejected before KVM login"

reset_mock

export MOCK_ATX_SETTINGS_CHANGE=1

assert_settings_failure
assert_validations 2

[[ ! -e "$PENDING" && ! -L "$PENDING" ]]

grep -Fxq 'login' "$TEST/events"
grep -Fxq 'logout' "$TEST/events"

echo "PASS 37 - Settings change during ATX precheck prevents reservation"

reset_mock

export MOCK_SYNC_CHANGE=settings

assert_settings_failure
assert_validations 3

[[ ! -e "$PENDING" ]]

grep -Fxq 'sync' "$TEST/events"
grep -Fxq 'logout' "$TEST/events"
grep -Fq 'no power command sent, pending operation released' \
    "$TEST/output"

echo "PASS 38 - Settings change during sync prevents power command, reservation released"

unset MOCK_SYNC_CHANGE

printf '%s\n' \
    '{"schema_version":1,"power_enabled":true}' \
    > "$TEST/persistent/settings.json"

run_worker
assert_clicks 1
[[ ! -e "$PENDING" ]]

echo "PASS 39 - Re-enabled settings allow a new start after a released reservation"

reset_mock

run_worker
assert_clicks 1
assert_validations 3

[[ ! -e "$PENDING" && ! -L "$PENDING" ]]

grep -Fxq 'logout' "$TEST/events"

echo "PASS 40 - Valid settings pass all three checkpoints"

echo
reset_mock
export MOCK_NOT_READY=1

expect_failure
assert_clicks 0
[[ ! -e "$PENDING" ]]
grep -Fq "Server not ready for power-on - no power command sent, pending operation released" \
    "$TEST/output"

unset MOCK_NOT_READY

run_worker
assert_clicks 1
[[ ! -e "$PENDING" ]]

echo "PASS 41 - Server not ready: reservation released, next start works"

echo
echo "=== Syslog Event Sequence Tests ==="

assert_events() {
    local ENTRY

    for ENTRY in "$@"; do
        printf '%s|c6111f4e-509a-40ad-8d4f-0d2ead4e71a6|test-server|%s\n' \
            "${ENTRY%%:*}" "${ENTRY#*:}"
    done | diff -u - "$TEST/syslog-events"
}

PRECHECK_EVENTS=(
    info:kvm_authentication
    info:kvm_authenticated
    info:kvm_port_selection
    info:kvm_port_verified
    info:atx_precheck_passed
)

PREPARATION_EVENTS=(
    "${PRECHECK_EVENTS[@]}"
    info:pending_created
    info:power_command_preparation
)

reset_mock
run_worker

assert_events \
    "${PREPARATION_EVENTS[@]}" \
    info:power_command_accepted \
    info:boot_verification \
    info:boot_verified \
    info:pending_cleared

echo "PASS 42 - Successful start event sequence"

reset_mock
export MOCK_SWITCH_FAIL=1
expect_failure

assert_events \
    info:kvm_authentication \
    info:kvm_authenticated \
    info:kvm_port_selection \
    err:operation_failed

echo "PASS 43 - KVM switch failure event sequence"

reset_mock
export MOCK_CLICK_FAIL=1
expect_failure
[[ -s "$PENDING" ]]

assert_events \
    "${PREPARATION_EVENTS[@]}" \
    err:operation_failed

echo "PASS 44 - Uncertain power command event sequence"

reset_mock
export MOCK_SYNC_CHANGE=settings
expect_failure
[[ ! -e "$PENDING" ]]

assert_events \
    "${PREPARATION_EVENTS[@]}" \
    info:pending_released \
    err:operation_failed

echo "PASS 45 - Released reservation event sequence"

echo "SUCCESS - All 45 server start worker tests passed"

#!/bin/bash

set -euo pipefail
umask 077

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager"

TEST=$(mktemp -d /tmp/rsm-kvm-safety.XXXXXX)
trap 'rm -rf -- "$TEST"' EXIT

export TEST

mkdir -p \
    "$TEST/scripts/providers" \
    "$TEST/include" \
    "$TEST/runtime" \
    "$TEST/persistent/secrets" \
    "$TEST/persistent/state"

echo "=== Prepare Isolated Environment ==="

for SCRIPT in kvm-switch preconditions; do
    sed \
        -e "s|/boot/config/plugins/remote.server.manager|$TEST/persistent|g" \
        -e "s|/run/remote-server-manager|$TEST/runtime|g" \
        -e 's|mountpoint -q /boot|mountpoint -q /|' \
        "$SOURCE/scripts/$SCRIPT.sh" \
        > "$TEST/scripts/$SCRIPT.sh"
done

cp "$SOURCE/scripts/validate-revision.php" \
    "$TEST/scripts/validate-revision.php"

cp "$SOURCE/scripts/credentials.sh" \
    "$TEST/scripts/credentials.sh"

sed \
    "s|/boot/config/plugins/remote.server.manager/servers.json|$TEST/servers.json|g" \
    "$SOURCE/include/servers.php" \
    > "$TEST/include/servers.php"

cp "$REPO/tests/fixtures/servers.json" \
    "$TEST/servers.json"

cp "$TEST/servers.json" "$TEST/servers.original"

cat > "$TEST/persistent/secrets/credentials.conf" <<'CONFIG'
KVM_URL="https://mock.invalid"
KVM_USER="mock"
KVM_PASSWORD="mock"
CONFIG

cat > "$TEST/scripts/providers/glinet-kvm.sh" <<'MOCK'
kvm_login() {
    [[ "/proc/$$/fd/8" -ef "$TEST/runtime/worker.lock" ]]
    [[ "/proc/$$/fd/9" -ef "$TEST/runtime/management.lock" ]]

    local RC=0
    flock -s -n -E 99 "$TEST/runtime/worker.lock" true || RC=$?
    [[ "$RC" -eq 99 ]] || return 1
    RC=0
    flock -s -n -E 99 "$TEST/runtime/management.lock" true || RC=$?
    [[ "$RC" -eq 99 ]] || return 1

    echo "login" >> "$TEST/events"
}

kvm_switch_port() {
    echo "switch $1 $2" >> "$TEST/events"
}

kvm_verify_port() {
    echo "verify $1 $2" >> "$TEST/events"
}

kvm_logout() {
    echo "logout" >> "$TEST/events"
}
MOCK

echo
echo "=== Isolation Validation ==="

grep -Fxq "PERSISTENT=\"$TEST/persistent\"" \
    "$TEST/scripts/kvm-switch.sh"

grep -Fxq "LOCK=\"$TEST/runtime/management.lock\"" \
    "$TEST/scripts/kvm-switch.sh"

grep -Fxq "RUNTIME=\"$TEST/runtime\"" \
    "$TEST/scripts/kvm-switch.sh"

grep -Fq "$TEST/servers.json" \
    "$TEST/include/servers.php"

if grep -Eq \
    '/mnt/cache|/boot/config|/run/remote-server-manager|/var/lock/unraid2-control.lock' \
    "$TEST/scripts/kvm-switch.sh" \
    "$TEST/scripts/preconditions.sh" \
    "$TEST/include/servers.php"; then

    echo "FAIL - Production path detected"
    exit 1
fi

bash -n "$TEST/scripts/kvm-switch.sh"

REVISION=$(sha256sum "$TEST/servers.json" | awk '{print $1}')
STALE=$(printf '%064d' 0)

[[ "$REVISION" != "$STALE" ]]

/usr/bin/php -d auto_prepend_file= \
    "$TEST/scripts/validate-revision.php" "$REVISION"

echo "PASS - Isolated paths and registry verified"

PASSED=0

expect_exit() {
    local EXPECTED="$1"
    shift

    local RC=0

    rm -f "$TEST/events"

    bash "$TEST/scripts/kvm-switch.sh" "$@" \
        > "$TEST/output.json" \
        2> "$TEST/output.stderr" || RC=$?

    if [[ "$RC" -ne "$EXPECTED" ]]; then
        echo "FAIL - Expected exit $EXPECTED, received $RC"
        cat "$TEST/output.stderr"
        exit 1
    fi

    if [[ "$EXPECTED" -ne 0 ]]; then
        [[ ! -e "$TEST/events" ]] || {
            echo "FAIL - Unexpected provider interaction"
            cat "$TEST/events"
            exit 1
        }
    fi
}

pass() {
    PASSED=$((PASSED + 1))
    printf 'PASS %02d - %s\n' "$PASSED" "$1"
}

echo
assert_successful_switch() {
    expect_exit 0 2 1.3 "$REVISION"

    jq -e '
        .ok == true and
        .active_port == 2 and
        .active_id == "1.3" and
        .synced == true and
        .kvm_url == "https://mock.invalid"
    ' "$TEST/output.json" >/dev/null

    printf '%s\n' \
        login \
        'switch 2 1.3' \
        'verify 2 1.3' \
        logout | cmp - "$TEST/events"

    flock -n "$TEST/runtime/worker.lock" true
    flock -n "$TEST/runtime/management.lock" true

    cmp "$TEST/servers.original" "$TEST/servers.json"
}

echo "=== KVM Revision Safety Tests ==="

expect_exit 64 2 1.3
pass "Missing revision rejected"

expect_exit 64 2 1.3 invalid
pass "Invalid revision rejected"

expect_exit 79 2 1.3 "$STALE"
pass "Stale revision rejected before provider login"

(
    exec 7>"$TEST/runtime/worker.lock"
    flock -n 7

    expect_exit 75 2 1.3 "$STALE"
)

pass "Worker lock checked before revision"

(
    exec 7>"$TEST/runtime/management.lock"
    flock -n 7

    expect_exit 75 2 1.3 "$STALE"
)

pass "Management lock checked before revision"

jq '.servers[2].name = "Changed Server"' \
    "$TEST/servers.original" > "$TEST/servers.json"

expect_exit 79 2 1.3 "$REVISION"
pass "Registry modification invalidates previous revision"

cp "$TEST/servers.original" "$TEST/servers.json"

rm "$TEST/servers.json"

expect_exit 69 2 1.3 "$REVISION"
pass "Missing registry rejected"

printf '%s\n' 'invalid JSON' > "$TEST/servers.json"

expect_exit 69 2 1.3 "$REVISION"
pass "Corrupted registry rejected"

cp "$TEST/servers.original" "$TEST/servers.json"

touch "$TEST/runtime/power-enabled"

assert_successful_switch

[[ -f "$TEST/runtime/power-enabled" ]]
[[ ! -L "$TEST/runtime/power-enabled" ]]

pass "KVM switching allowed with power runtime marker"

PENDING="$TEST/persistent/state/server-start.pending"

touch "$PENDING"
expect_exit 76 2 1.3 "$REVISION"

[[ -f "$TEST/runtime/power-enabled" ]]
[[ -f "$PENDING" ]]

rm "$PENDING"
pass "Pending operation rejected with power runtime marker"

(
    exec 7>"$TEST/runtime/worker.lock"
    flock -n 7

    expect_exit 75 2 1.3 "$REVISION"
)

pass "Worker lock enforced with power runtime marker"

(
    exec 7>"$TEST/runtime/management.lock"
    flock -n 7

    expect_exit 75 2 1.3 "$REVISION"
)

pass "Management lock enforced with power runtime marker"

rm "$TEST/runtime/power-enabled"

ln -s nonexistent "$PENDING"
expect_exit 76 2 1.3 "$REVISION"
rm "$PENDING"
pass "Dangling pending symlink rejected"

rmdir "$TEST/persistent/state"
expect_exit 69 2 1.3 "$REVISION"
mkdir "$TEST/persistent/state"
pass "Missing persistent state rejected"

ln -s nonexistent "$TEST/runtime/power-enabled"

assert_successful_switch

[[ -L "$TEST/runtime/power-enabled" ]]
[[ "$(readlink "$TEST/runtime/power-enabled")" == "nonexistent" ]]

rm "$TEST/runtime/power-enabled"

pass "KVM switching allowed with dangling runtime marker"

mv "$TEST/persistent/state" "$TEST/persistent/state-real"
ln -s "$TEST/persistent/state-real" "$TEST/persistent/state"
expect_exit 69 2 1.3 "$REVISION"
rm "$TEST/persistent/state"
mv "$TEST/persistent/state-real" "$TEST/persistent/state"
pass "Symlinked persistent state rejected"

mv "$TEST/persistent/secrets/credentials.conf" \
    "$TEST/persistent/secrets/credentials.bak"

expect_exit 69 2 1.3 "$REVISION"

mv "$TEST/persistent/secrets/credentials.bak" \
    "$TEST/persistent/secrets/credentials.conf"

pass "Missing credentials rejected"

expect_exit 0 2 1.3 "$REVISION"

jq -e '
    .ok == true and
    .active_port == 2 and
    .active_id == "1.3" and
    .synced == true and
    .kvm_url == "https://mock.invalid"
' "$TEST/output.json" >/dev/null

printf '%s\n' \
    login \
    'switch 2 1.3' \
    'verify 2 1.3' \
    logout | cmp - "$TEST/events"

pass "Valid revision permits exact provider sequence"

flock -n "$TEST/runtime/worker.lock" true
flock -n "$TEST/runtime/management.lock" true

pass "Both locks released after operation"

cmp "$TEST/servers.original" "$TEST/servers.json"

pass "Registry integrity preserved"

[[ "$PASSED" -eq 20 ]]

echo
echo "SUCCESS - All $PASSED KVM safety tests passed"

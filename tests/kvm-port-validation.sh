#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SOURCE="$REPO/source/boot/config/kvm/unraid2-control.sh"
TEST=$(mktemp -d /tmp/rsm-port-validation.XXXXXX)

trap 'rm -rf -- "$TEST"' EXIT

mkdir -p "$TEST/bin" "$TEST/data" "$TEST/auth"

echo "=== Prepare Isolated Test Environment ==="

cp "$SOURCE" "$TEST/control.sh"

sed -i \
    -e "s|^BASE=.*|BASE=\"$TEST/data\"|" \
    -e "s|^LOCK=.*|LOCK=\"$TEST/control.lock\"|" \
    -e "s|^mountpoint -q /mnt/cache|mountpoint -q \"$TEST\"|" \
    -e "s|/var/tmp/unraid2-auth.XXXXXX|$TEST/auth/session.XXXXXX|" \
    -e 's/^SHUTDOWN_TIMEOUT=300$/SHUTDOWN_TIMEOUT=10/' \
    "$TEST/control.sh"

cat > "$TEST/data/credentials.conf" <<'CONFIG'
KVM_URL="https://mock.invalid"
KVM_USER="mock"
KVM_PASSWORD="mock"
TARGET_IP="192.0.2.10"
BOOT_TIMEOUT=10
POLL_INTERVAL=0
CONFIG

touch "$TEST/data/unraid2_shutdown_ed25519"
touch "$TEST/data/known_hosts"

export MOCK_ROOT="$TEST"

cat > "$TEST/bin/curl" <<'MOCK'
#!/bin/bash

set -euo pipefail

URL="${!#}"

case "$URL" in
    https://mock.invalid/api/auth/login)
        cat >/dev/null
        echo '{"ok":true,"result":{"token":"mock-token"}}'
        ;;

    https://mock.invalid/api/auth/logout)
        echo "logout" >> "$MOCK_ROOT/events"
        echo '{"ok":true,"result":{}}'
        ;;

    https://mock.invalid/api/switch)
        COUNT=$(cat "$MOCK_ROOT/switch-count")
        COUNT=$((COUNT + 1))
        echo "$COUNT" > "$MOCK_ROOT/switch-count"

        PORT=2
        SYNCED=true

        case "$MOCK_SCENARIO" in
            wrong-port)
                PORT=1
                ;;
            unsynchronized)
                SYNCED=false
                ;;
            unavailable)
                exit 7
                ;;
            invalid-response)
                echo '{"ok":true,"result":{}}'
                exit 0
                ;;
            before-command)
                if (( COUNT >= 5 )); then
                    PORT=1
                fi
                ;;
            during-polling)
                if (( COUNT >= 6 )); then
                    PORT=1
                fi
                ;;
        esac

        jq -n \
            --argjson port "$PORT" \
            --arg id "1.$((PORT + 1))" \
            --argjson synced "$SYNCED" \
            '{ok:true,result:{summary:{
                active_port:$port,
                active_id:$id,
                synced:$synced
            }}}'
        ;;

    https://mock.invalid/api/atx)
        echo "atx-status" >> "$MOCK_ROOT/events"

        POWER=off

        if [[ "$MOCK_ACTION" == "stop" ]]; then
            POWER=on
        fi

        jq -n --arg power "$POWER" \
            '{ok:true,result:{
                enabled:true,
                busy:false,
                power:$power
            }}'
        ;;

    https://mock.invalid/api/atx/click?button=power)
        echo "atx-click" >> "$MOCK_ROOT/events"
        echo '{"ok":true,"result":{}}'
        ;;

    *)
        echo "ERROR - Unexpected mock API request" >&2
        exit 99
        ;;
esac
MOCK

cat > "$TEST/bin/ssh" <<'MOCK'
#!/bin/bash
echo "ssh-shutdown" >> "$MOCK_ROOT/events"
exit 0
MOCK

cat > "$TEST/bin/ping" <<'MOCK'
#!/bin/bash
[[ "$MOCK_ACTION" == "stop" ]]
MOCK

cat > "$TEST/bin/mountpoint" <<'MOCK'
#!/bin/bash
exit 0
MOCK

cat > "$TEST/bin/sync" <<'MOCK'
#!/bin/bash
exit 0
MOCK

chmod 700 "$TEST/bin/"*

export PATH="$TEST/bin:$PATH"

echo
echo "=== Isolation Validation ==="

bash -n "$TEST/control.sh"

grep -Fx "BASE=\"$TEST/data\"" "$TEST/control.sh"
grep -Fx "LOCK=\"$TEST/control.lock\"" "$TEST/control.sh"
grep -F "$TEST/auth/session.XXXXXX" "$TEST/control.sh"

for CMD in curl ssh ping mountpoint sync; do
    [[ "$(command -v "$CMD")" == "$TEST/bin/$CMD" ]]
done

echo "OK - Mock commands verified"

PASSED=0

run_test() {
    local NAME="$1"
    local ACTION="$2"
    local SCENARIO="$3"
    local ERROR="$4"
    local EXPECTED_COMMANDS="$5"
    local EXPECTED_PENDING="$6"
    local RC=0
    local COMMANDS
    local PENDING

    echo
    echo "=== $NAME ==="

    export MOCK_ACTION="$ACTION"
    export MOCK_SCENARIO="$SCENARIO"

    echo 0 > "$TEST/switch-count"
    : > "$TEST/events"

    rm -f "$TEST/data/"*.pending

    timeout 20 bash "$TEST/control.sh" "$ACTION" \
        > "$TEST/output.log" 2>&1 || RC=$?

    cat "$TEST/output.log"

    [[ "$RC" -eq 1 ]]
    grep -Fq "$ERROR" "$TEST/output.log"

    COMMANDS=$(awk '
        /^(atx-click|ssh-shutdown)$/ {n++}
        END {print n+0}
    ' "$TEST/events")

    [[ "$COMMANDS" -eq "$EXPECTED_COMMANDS" ]]

    PENDING=$(find "$TEST/data" -maxdepth 1 \
        -name '*.pending' | wc -l)

    [[ "$PENDING" -eq "$EXPECTED_PENDING" ]]

    if [[ "$EXPECTED_PENDING" -eq 1 ]]; then
        [[ -f "$TEST/data/unraid2-$ACTION.pending" ]]
    fi

    if [[ "$EXPECTED_COMMANDS" -eq 1 ]]; then
        case "$ACTION" in
            start)
                grep -Fxq "atx-click" "$TEST/events"
                ;;
            stop)
                grep -Fxq "ssh-shutdown" "$TEST/events"
                ;;
        esac
    fi

    grep -Fxq "logout" "$TEST/events"

    [[ -z "$(find "$TEST/auth" -type f -print)" ]]

    flock -n "$TEST/control.lock" true

    PASSED=$((PASSED + 1))

    echo "PASS - $NAME"
}

run_test \
    "Test 1 - Startup with wrong port" \
    start wrong-port \
    "KVM port mismatch" 0 0

run_test \
    "Test 2 - Shutdown with wrong port" \
    stop wrong-port \
    "KVM port mismatch" 0 0

run_test \
    "Test 3 - Port change before ATX command" \
    start before-command \
    "KVM port mismatch" 0 1

run_test \
    "Test 4 - Port change before SSH command" \
    stop before-command \
    "KVM port mismatch" 0 1

run_test \
    "Test 5 - Port change during boot polling" \
    start during-polling \
    "KVM port mismatch" 1 1

run_test \
    "Test 6 - Port change during shutdown polling" \
    stop during-polling \
    "KVM port mismatch" 1 1

run_test \
    "Test 7 - Unsynchronized KVM" \
    start unsynchronized \
    "Invalid or unsynchronized KVM switch state" 0 0

run_test \
    "Test 8 - Switch API unavailable" \
    start unavailable \
    "Unable to determine active KVM port" 0 0

run_test \
    "Test 9 - Invalid API response" \
    start invalid-response \
    "Invalid or unsynchronized KVM switch state" 0 0

echo
echo "=== Regression Test Summary ==="
echo "SUCCESS - $PASSED/9 tests passed"

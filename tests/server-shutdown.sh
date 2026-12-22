#!/bin/bash

# Remote shutdown from the API to the target, with a real SSH server on
# localhost. Only the paths, ping and /sbin/shutdown are replaced.

set -euo pipefail
umask 077

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager"

TEST="$(mktemp -d /tmp/rsm-shutdown.XXXXXX)"
SSHD=""

stop_sshd() {
    [[ -z "$SSHD" ]] || kill "$SSHD" 2>/dev/null || true
    [[ -z "$SSHD" ]] || wait "$SSHD" 2>/dev/null || true
    SSHD=""
}

trap 'stop_sshd; rm -rf -- "$TEST"' EXIT

export RSM_LOCK_WAIT=1
export RSM_KVM_LOCK_WAIT=1

PLUGIN="$TEST/plugin"
CONFIG="$TEST/config"
RUNTIME="$TEST/runtime"
TARGET="$TEST/target"

mkdir -p "$PLUGIN" "$CONFIG/state" "$RUNTIME" "$TARGET"
cp -a "$SOURCE/include" "$SOURCE/scripts" "$PLUGIN/"

find "$PLUGIN" -type f -exec sed -i \
    -e "s|/usr/local/emhttp/plugins/remote.server.manager|$PLUGIN|g" \
    -e "s|/run/remote-server-manager|$RUNTIME|g" \
    -e "s|/boot/config/plugins/remote.server.manager|$CONFIG|g" \
    -e "s|'/boot'|'/'|g" \
    -e 's|mountpoint -q /boot|mountpoint -q /|g' \
    -e "s|/bin/ping|$TEST/ping|g" \
    -e "s|/sbin/shutdown|$TARGET/shutdown|g" \
    -e "s|/root/.ssh|$TARGET/ssh|g" \
    -e "s|/etc/ssh/ssh_host_ed25519_key|$TARGET/host_first|g" \
    -e "s|/proc/self/mounts|$TEST/mounts|g" {} +

if grep -rnE "/run/remote-server-manager|/boot/config|[^t]/sbin/shutdown|/root/\.ssh" \
    "$PLUGIN" | grep -v 'target/shutdown'; then
    echo "FAIL - Production path detected"
    exit 1
fi

cat > "$PLUGIN/include/local-network.php" <<'PHP'
<?php

function getLocalIPv4Addresses(): array
{
    return ['192.0.2.100'];
}
PHP

cat > "$TEST/ping" <<MOCK
#!/bin/bash
case "\$(cat "$TEST/network")" in
    ONLINE) exit 0 ;;
    UNREACHABLE) exit 1 ;;
    *) exit 2 ;;
esac
MOCK

cat > "$TARGET/shutdown" <<MOCK
#!/bin/bash
echo "\$*" >> "$TARGET/shutdown-calls"
case "\$(cat "$TARGET/mode")" in
    clean) echo UNREACHABLE > "$TEST/network" ;;
    drop) echo UNREACHABLE > "$TEST/network"; kill -9 "\$(ps -o ppid= -p "\$PPID")" ;;
    refuse) exit 1 ;;
esac
MOCK

chmod 755 "$TEST/ping" "$TARGET/shutdown"

cat > "$TEST/request.php" <<'PHP'
<?php

function csrf_terminate(): void
{
    exit;
}

$_SERVER['REQUEST_METHOD'] = 'POST';
$_POST = json_decode($argv[1], true);

ob_start();
register_shutdown_function(function (): void {
    echo json_encode(
        ['http' => http_response_code() ?: 200] +
        json_decode(ob_get_clean(), true)
    );
});

require __DIR__ . '/plugin/include/backend.php';
PHP

for KEY in first second; do
    ssh-keygen -q -t ed25519 -N "" -f "$TARGET/host_$KEY"
done

mkdir -p /run/sshd
PORT=$(/usr/bin/php -r '
    $s = stream_socket_server("tcp://127.0.0.1:0");
    echo explode(":", stream_socket_get_name($s, false))[1];')

start_sshd() {
    stop_sshd
    /usr/sbin/sshd -D -e -f /dev/null -p "$PORT" \
        -h "$TARGET/host_$1" \
        -o ListenAddress=127.0.0.1 \
        -o PidFile=none \
        -o AuthorizedKeysFile="$TARGET/ssh/authorized_keys" \
        -o StrictModes=no \
        -o PermitRootLogin=yes \
        -o UsePAM=yes 2> "$TEST/sshd.log" &
    SSHD=$!

    for _ in {1..50}; do
        [[ -z "$(ssh-keyscan -T 1 -p "$PORT" 127.0.0.1 2>/dev/null)" ]] ||
            return 0
        sleep 0.1
    done

    echo "FAIL - SSH server did not start"
    cat "$TEST/sshd.log"
    exit 1
}

jq --argjson port "$PORT" '
    .servers[2].management_ip = "127.0.0.1" |
    .servers[2].remote_shutdown = {enabled: true, ssh_port: $port} |
    .servers[2].timeouts.poll_interval = 1
' "$REPO/tests/fixtures/servers.json" > "$TEST/servers.json"

configure() {
    jq "${1:-.}" "$TEST/servers.json" > "$CONFIG/servers.json"
    REVISION=$(sha256sum "$CONFIG/servers.json" | awk '{print $1}')
}

reset() {
    configure
    echo ONLINE > "$TEST/network"
    echo clean > "$TARGET/mode"
    rm -f "$TARGET/shutdown-calls"
}

echo '{"schema_version":1,"power_enabled":true}' > "$CONFIG/settings.json"
touch "$RUNTIME/power-enabled"

api() {
    /usr/bin/php -d auto_prepend_file= "$TEST/request.php" "$1" \
        2>> "$TEST/php.log"
}

setup_test() {
    api "$(jq -nc --arg fingerprint "${1:-}" '{
        action: "shutdown_setup_test", server_id: "unraid2",
        fingerprint: $fingerprint}')"
}

shutdown_request() {
    api "$(jq -nc --arg revision "$REVISION" --arg id "${1:-unraid2}" \
        --arg answer "${2-y}" '{
        action: "job_start", operation: "server_shutdown",
        server_id: $id, revision: $revision, confirmation: $answer}')"
}

# Run a shutdown and wait for the worker.
run_shutdown() {
    RESPONSE=$(shutdown_request)
    jq -e '.http == 202' <<< "$RESPONSE" >/dev/null || {
        echo "FAIL - Job not started: $RESPONSE"
        exit 1
    }
    flock -w 60 "$RUNTIME/worker.lock" true
}

PASS=0

pass() {
    PASS=$((PASS + 1))
    echo "PASS - $1"
}

check() {
    if ! jq -e "$3" <<< "$2" >/dev/null; then
        echo "FAIL - $1"
        echo "$2"
        cat "$TEST/php.log" "$TEST/sshd.log" "$RUNTIME/operation.log" \
            2>/dev/null || true
        exit 1
    fi

    pass "$1"
}

result() {
    check "$1" "$(cat "$RUNTIME/last-power.json")" \
        ".job.action == \"server_shutdown\" and ($2)"
}

calls() {
    cat "$TARGET/shutdown-calls" 2>/dev/null || true
}

echo "=== Setup ==="

reset
start_sshd first
: > "$TEST/mounts"

PRECHECK='{"action":"shutdown_precheck","server_id":"unraid2"}'

check "Setup missing reported" "$(api "$PRECHECK")" '.ok and .ready == false'

run_shutdown
result "Shutdown without setup fails" \
    '.job.status == "failed" and (.log | contains("not set up"))'

RESPONSE=$(api '{"action":"shutdown_setup_get"}')
check "Install command returned" "$RESPONSE" \
    '.ok and (.command | contains("restrict,command="))'
jq -r .command <<< "$RESPONSE" > "$TEST/install.sh"

[[ "$(api '{"action":"shutdown_setup_get"}' | jq -r .command)" == \
   "$(cat "$TEST/install.sh")" ]]
pass "Key created only once"

RESPONSE=$(setup_test)
check "Host key must be confirmed" "$RESPONSE" \
    '.state == "confirm" and .changed == false'
FINGERPRINT=$(jq -r .fingerprint <<< "$RESPONSE")

check "Wrong fingerprint not accepted" "$(setup_test SHA256:other)" \
    '.state == "confirm"'
[[ ! -e "$CONFIG/secrets/shutdown_known_hosts" ]]

check "Missing key on the target reported" "$(setup_test "$FINGERPRINT")" \
    '.state == "failed" and (.message | contains("does not accept"))'

mkdir -p "$TARGET/ssh"
printf 'ssh-ed25519 AAAAexisting other-user' > "$TARGET/ssh/authorized_keys"
bash "$TEST/install.sh" > "$TEST/install.log"
bash "$TEST/install.sh" > "$TEST/install.log"
grep -Fq "$FINGERPRINT" "$TEST/install.log"
[[ "$(wc -l < "$TARGET/ssh/authorized_keys")" == 2 ]]
grep -Fxq 'ssh-ed25519 AAAAexisting other-user' "$TARGET/ssh/authorized_keys"
pass "Install command keeps other keys and shows the same fingerprint"

check "Login test succeeds" "$(setup_test)" '.state == "ready"'
[[ -z "$(calls)" ]]
pass "Login test shuts nothing down"

echo
echo "=== Restricted Key ==="

for COMMAND in id "shutdown; id" "check -x" ""; do
    RC=0
    OUTPUT=$(ssh -F /dev/null -n -p "$PORT" \
        -i "$CONFIG/secrets/shutdown_key" -o IdentitiesOnly=yes \
        -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o LogLevel=ERROR root@127.0.0.1 "$COMMAND" 2>/dev/null) || RC=$?
    [[ "$RC" == 64 && -z "$OUTPUT" ]]
done
[[ -z "$(calls)" ]]
pass "Key runs nothing but check and shutdown"

echo
echo "=== Shutdown ==="

run_shutdown
result "Clean shutdown completed" \
    '.job.status == "completed" and (.log | contains("SUCCESS"))'
[[ "$(calls)" == "-h now" ]]
pass "Exactly one shutdown -h now"

[[ -z "$(find "$RUNTIME" -name '.shutdown-*')" ]]
pass "No key copies left in RAM"

check "Shutdown listed in the history" "$(api '{"action":"history_list"}')" \
    '.records[0].action == "server_shutdown" and .records[0].status == "completed"'

reset
echo drop > "$TARGET/mode"
run_shutdown
result "Lost connection still verified" \
    '.job.status == "completed" and (.log | contains("Connection lost"))'
[[ "$(calls)" == "-h now" ]]

reset
echo refuse > "$TARGET/mode"
run_shutdown
result "Refused command reported" \
    '.job.status == "failed" and (.log | contains("refused the shutdown"))'

reset
echo ignore > "$TARGET/mode"
sed -i 's|^SHUTDOWN_TIMEOUT=.*|SHUTDOWN_TIMEOUT=2|' \
    "$PLUGIN/scripts/server-shutdown.sh"
run_shutdown
result "Server still running reported, nothing forced" \
    '.job.status == "failed" and (.log | contains("Nothing was forced"))'
[[ "$(calls)" == "-h now" ]]
pass "Command not repeated after the timeout"

echo
echo "=== Refusals ==="

reset
for ANSWER in Y N yes "" "y "; do
    check "Answer '$ANSWER' refused" "$(shutdown_request unraid2 "$ANSWER")" \
        '.http == 400 and .error == "Shutdown not confirmed"'
done

check "Unraid host refused" "$(shutdown_request unraid1)" '.http == 409'
check "Server without remote shutdown refused" \
    "$(shutdown_request omv)" '.http == 409'

configure '.servers[2].management_ip = "192.0.2.100"'
check "Local IP address refused" "$(shutdown_request)" '.http == 409'

configure '.servers[2].enabled = false'
check "Disabled server refused" "$(shutdown_request)" '.http == 409'

reset
REVISION=$(printf '%064d' 0)
check "Changed configuration refused" "$(shutdown_request)" '.http == 409'

reset
rm "$RUNTIME/power-enabled"
check "Disabled power management refused" "$(shutdown_request)" '.http == 403'
touch "$RUNTIME/power-enabled"

touch "$CONFIG/state/server-start.pending"
check "Unconfirmed start blocks the shutdown" \
    "$(shutdown_request)" '.http == 409'
rm "$CONFIG/state/server-start.pending"

echo UNREACHABLE > "$TEST/network"
run_shutdown
result "Offline server refused" \
    '.job.status == "failed" and (.log | contains("Shutdown refused"))'

reset
start_sshd second
run_shutdown
result "Another machine at the address refused" \
    '.job.status == "failed" and (.log | contains("no shutdown command sent"))'

check "Changed host key reported" "$(setup_test)" \
    '.state == "confirm" and .changed'

stop_sshd
check "Missing SSH server reported" "$(setup_test)" \
    '.state == "failed" and (.message | contains("No SSH server"))'

[[ -z "$(calls)" ]]
pass "No refused request reached the target"

echo
echo "=== Mounted Shares ==="

cat > "$TEST/mounts" <<'MOUNTS'
//NAS/backup /mnt/remotes/my\040backup cifs rw,vers=3.1.1,addr=127.0.0.1,soft 0 0
nas:/export /mnt/remotes/nfs nfs4 rw,clientaddr=192.0.2.100,addr=127.0.0.1 0 0
//other/x /mnt/remotes/other cifs rw,addr=127.0.0.10 0 0
/dev/sda1 /boot vfat rw 0 0
MOUNTS

check "Shares of the target listed" "$(api "$PRECHECK")" \
    '.ready and .mounts == ["/mnt/remotes/my backup", "/mnt/remotes/nfs"]'

echo
echo "SUCCESS - Remote shutdown tests passed ($PASS checks)"

#!/bin/bash

set -euo pipefail
umask 077

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PROVIDER="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/scripts/providers/glinet-kvm.sh"

TEST=$(mktemp -d /tmp/rsm-glinet-provider.XXXXXX)
MOCK="$TEST/bin"
STATE="$TEST/switch.json"

trap 'rm -rf -- "$TEST"' EXIT

mkdir -p "$MOCK"

export MOCK_STATE="$STATE"

cat > "$STATE" <<'JSON'
{
  "ok": true,
  "result": {
    "summary": {
      "active_id": "1.3",
      "active_port": 2,
      "synced": true
    },
    "model": {
      "ports": [
        {"channel":0,"id":"1.1","name":"Unraid1"},
        {"channel":1,"id":"1.2","name":"OMV"},
        {"channel":2,"id":"1.3","name":"Unraid2"},
        {"channel":3,"id":"1.4","name":""}
      ]
    },
    "video": {"links":[true,true,true,false]},
    "usb_otg": {"links":[true,true,true,false]}
  }
}
JSON

cat > "$MOCK/curl" <<'BASH'
#!/bin/bash
set -euo pipefail

METHOD="GET"
URL=""

while (($#)); do
    case "$1" in
        -X)
            METHOD="$2"
            shift 2
            ;;
        *)
            URL="$1"
            shift
            ;;
    esac
done

case "$URL" in
    */api/auth/login)
        if [[ "${MOCK_LOGIN_FAIL:-0}" == 1 ]]; then
            echo '{"ok":false}'
        else
            echo '{"ok":true,"result":{"token":"mock-token"}}'
        fi
        ;;

    */api/auth/logout)
        echo '{"ok":true}'
        ;;

    */api/switch/set_active*)
        [[ "$METHOD" == POST ]] || exit 1

        PORT="${URL##*=}"

        jq --argjson p "$PORT" '
            .result.summary.active_port = $p |
            .result.summary.active_id =
                (.result.model.ports[] |
                    select(.channel == $p) | .id) |
            .result.summary.synced = true
        ' "$MOCK_STATE" > "$MOCK_STATE.tmp"

        mv "$MOCK_STATE.tmp" "$MOCK_STATE"
        echo '{"ok":true,"result":{}}'
        ;;

    */api/switch)
        if [[ "${MOCK_UNSYNCED:-0}" == 1 ]]; then
            jq '.result.summary.synced = false' "$MOCK_STATE"
        else
            cat "$MOCK_STATE"
        fi
        ;;

    */api/atx)
        echo '{"ok":true,"result":{"enabled":true,"busy":false,"power":"on","leds":{"power":true,"hdd":false}}}'
        ;;

    *)
        echo "Unexpected mock URL: $URL" >&2
        exit 1
        ;;
esac
BASH

cat > "$MOCK/sleep" <<'BASH'
#!/bin/bash
exit 0
BASH

chmod 755 "$MOCK/curl" "$MOCK/sleep"

export PATH="$MOCK:$PATH"

source "$PROVIDER"

KVM_URL="https://mock-kvm.local"
KVM_USER="test"
KVM_PASSWORD="mock-password"

echo "=== Test 1 - Authentication ==="

kvm_login

[[ -s "$KVM_AUTH_FILE" ]]
[[ "$(stat -c '%a' "$KVM_AUTH_FILE")" == 600 ]]

grep -q 'auth_token=mock-token' "$KVM_AUTH_FILE"

echo "PASS - Authentication"
echo "PASS - Auth file permissions 600"

echo
echo "=== Test 2 - Port Discovery ==="

PORTS=$(kvm_get_ports)

jq -e '
    length == 4 and
    .[0].name == "Unraid1" and
    .[1].name == "OMV" and
    .[2].name == "Unraid2" and
    .[3].index == 3 and
    .[2].active == true and
    .[3].video_connected == false
' <<< "$PORTS" >/dev/null

echo "PASS - All four ports detected"
echo "PASS - Active and disconnected ports identified"

echo
echo "=== Test 3 - Active Port ==="

kvm_get_active_port | jq -e '
    .active_port == 2 and
    .active_id == "1.3" and
    .synced == true
' >/dev/null

echo "PASS - Active port correctly identified"

echo
echo "=== Test 4 - Port Switching ==="

kvm_switch_port 3 "1.4"

kvm_verify_port 3 "1.4"

kvm_get_active_port | jq -e '
    .active_port == 3 and
    .active_id == "1.4" and
    .synced == true
' >/dev/null

echo "PASS - Port 4 selected and verified"

echo
echo "=== Test 5 - ATX State ==="

kvm_get_atx_state 3 "1.4" | jq -e '
    .enabled == true and
    .busy == false and
    .power == "on"
' >/dev/null

echo "PASS - ATX state retrieved"

echo
echo "=== Test 6 - Wrong Port Protection ==="

if kvm_get_atx_state 2 "1.3" >/dev/null 2>&1; then
    echo "FAIL - Wrong port accepted"
    exit 1
fi

echo "PASS - Wrong port rejected"

echo
echo "=== Test 7 - Unsynchronized Switch ==="

if MOCK_UNSYNCED=1 kvm_verify_port 3 "1.4" 2>/dev/null; then
    echo "FAIL - Unsynchronized switch accepted"
    exit 1
fi

echo "PASS - Unsynchronized switch rejected"

echo
echo "=== Test 8 - Invalid Port ==="

if kvm_switch_port 9 "1.9" >/dev/null 2>&1; then
    echo "FAIL - Unknown port accepted"
    exit 1
fi

echo "PASS - Unknown port rejected"

echo
echo "=== Test 9 - Logout and Cleanup ==="

AUTH_FILE="$KVM_AUTH_FILE"

kvm_logout

[[ ! -e "$AUTH_FILE" ]]
[[ -z "$KVM_AUTH_FILE" ]]

echo "PASS - Session closed"
echo "PASS - Authentication file removed"

echo
echo "=== Test 10 - Authentication Failure ==="

KVM_PASSWORD="invalid"

if MOCK_LOGIN_FAIL=1 kvm_login 2>/dev/null; then
    echo "FAIL - Invalid credentials accepted"
    exit 1
fi

[[ -z "$KVM_AUTH_FILE" ]]

echo "PASS - Failed authentication rejected"
echo "PASS - No temporary authentication file retained"

echo
echo "SUCCESS - All 10 provider tests passed"

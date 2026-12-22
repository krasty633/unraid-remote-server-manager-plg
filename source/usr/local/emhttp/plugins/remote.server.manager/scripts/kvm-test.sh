#!/bin/bash

# Test a KVM connection with the given credentials file. Read-only:
# no port is switched and no power command is sent.
#
# Exit codes: 10 unreachable, 11 certificate not trusted, 12 pinned key
# does not match, 13 login failed, 14 no usable KVM switch, 69 invalid
# credentials file, 75 busy.

set -euo pipefail
umask 077

CONFIG="${1:?Credentials file required}"
RUNTIME="/run/remote-server-manager"
LOCK="$RUNTIME/management.lock"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "$SCRIPT_DIR/credentials.sh"
load_kvm_credentials "$CONFIG" || exit 69

install -d -m 700 "$RUNTIME"

exec 9>"$LOCK"
flock -w "${RSM_KVM_LOCK_WAIT:-15}" 9 || exit 75

# A separate session, so that the cached one is neither used nor lost.
KVM_SESSION_DIR=$(mktemp -d "$RUNTIME/.kvm-test.XXXXXX")

source "$SCRIPT_DIR/providers/glinet-kvm.sh"

cleanup() {
    kvm_end_session >&2 || true
    rm -rf -- "$KVM_SESSION_DIR"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Check the connection before any credentials are sent.
RC=0
kvm_curl --output /dev/null "$KVM_URL/" || RC=$?

case "$RC" in
    0|22) ;;
    60) exit 11 ;;
    90) exit 12 ;;
    *) exit 10 ;;
esac

kvm_login >&2 || exit 13

PORTS=$(kvm_get_ports) || exit 14
jq -e 'length > 0' <<< "$PORTS" >/dev/null || exit 14

jq -n --argjson ports "$PORTS" '{ok: true, ports: $ports}'

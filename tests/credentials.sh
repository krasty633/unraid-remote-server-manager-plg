#!/bin/bash

set -euo pipefail
umask 077

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOADER="$REPO/source/usr/local/emhttp/plugins/remote.server.manager/scripts/credentials.sh"

TEST="$(mktemp -d /tmp/rsm-credentials.XXXXXX)"
trap 'rm -rf -- "$TEST"' EXIT

PASS=0
FAIL=0

# shellcheck source=/dev/null
source "$LOADER"

check() {
    local NAME="$1"
    shift

    if "$@"; then
        echo "PASS - $NAME"
        PASS=$((PASS + 1))
    else
        echo "FAIL - $NAME"
        FAIL=$((FAIL + 1))
    fi
}

FILE="$TEST/credentials.conf"

cat > "$FILE" <<'CONF'
# GL.iNet KVM
KVM_URL="https://kvm.example.invalid/"
  export KVM_USER='admin'
KVM_PASSWORD="p@ss $word \"x\" `id`"
CONF

load_kvm_credentials "$FILE"

check "Double quotes removed, trailing slash stripped" \
    [ "$KVM_URL" == "https://kvm.example.invalid" ]
check "Single quotes and export prefix" \
    [ "$KVM_USER" == "admin" ]
check "Value taken literally" \
    [ "$KVM_PASSWORD" == 'p@ss $word \"x\" `id`' ]

printf 'KVM_URL=https://kvm.invalid\r\nKVM_USER=u\r\nKVM_PASSWORD=p\r\n' > "$FILE"
load_kvm_credentials "$FILE"
check "CRLF line endings" \
    [ "$KVM_URL|$KVM_USER|$KVM_PASSWORD" == "https://kvm.invalid|u|p" ]

printf 'KVM_URL=https://kvm.invalid\nKVM_PASSWORD=last' > "$FILE"
load_kvm_credentials "$FILE"
check "Missing final newline" [ "$KVM_PASSWORD" == "last" ]

# Shell code in the file must never run.
MARKER="$TEST/executed"
cat > "$FILE" <<CONF
KVM_URL=https://kvm.invalid
KVM_USER=\$(touch "$MARKER")
KVM_PASSWORD=x; touch "$MARKER"
CONF

load_kvm_credentials "$FILE"
check "Command substitution not executed" [ ! -e "$MARKER" ]
check "Command substitution kept as text" \
    [ "$KVM_USER" == "\$(touch \"$MARKER\")" ]

printf 'touch %q\n' "$MARKER" > "$FILE"
RC=0
load_kvm_credentials "$FILE" 2>/dev/null || RC=$?
check "Shell statement rejected" [ "$RC" -ne 0 ]
check "Shell statement not executed" [ ! -e "$MARKER" ]

printf 'KVM_URL=https://kvm.invalid\nOTHER=1\n' > "$FILE"
RC=0
load_kvm_credentials "$FILE" 2>"$TEST/stderr" || RC=$?
check "Unknown key ignored" [ "$RC" -eq 0 ]
check "Unknown key warning" grep -Fq "unknown credentials key on line 2" "$TEST/stderr"

PATH_KEY_BEFORE="$PATH"
printf 'PATH=/nonexistent\n' > "$FILE"
load_kvm_credentials "$FILE" 2>/dev/null
check "Other variables untouched" [ "$PATH" == "$PATH_KEY_BEFORE" ]

RC=0
load_kvm_credentials "$TEST/missing.conf" 2>/dev/null || RC=$?
check "Missing file rejected" [ "$RC" -ne 0 ]

ln -s "$FILE" "$TEST/link.conf"
RC=0
load_kvm_credentials "$TEST/link.conf" 2>/dev/null || RC=$?
check "Symlinked file rejected" [ "$RC" -ne 0 ]

echo
echo "Passed: $PASS"
echo "Failed: $FAIL"

[[ "$FAIL" -eq 0 ]]

#!/bin/bash

# KVM credentials loader.
#
# The credentials file lives on the flash drive. It is parsed as plain
# KEY=VALUE data and is never executed, so a modified file cannot run
# code as root.
#
# Format:
#   # comment
#   KVM_URL=https://kvm.example.lan
#   KVM_USER=admin
#   KVM_PASSWORD="secret value"
#   KVM_PINNED_KEY=sha256//...   (optional)
#
# KVM_PINNED_KEY is the SHA256 hash of the KVM's public key. When it is
# set, exactly this key is accepted instead of a certificate that is
# trusted by the system.
#
# Values may be wrapped in single or double quotes. Quotes are removed,
# everything between them is taken literally (no variable expansion or
# escape processing). Unknown keys are ignored with a warning.

load_kvm_credentials() {
    local FILE="${1:?Credentials file required}"
    local LINE
    local KEY
    local VALUE
    local NUMBER=0

    KVM_URL=""
    KVM_USER=""
    KVM_PASSWORD=""
    KVM_PINNED_KEY=""

    [[ -f "$FILE" && -r "$FILE" && ! -L "$FILE" ]] || {
        printf 'ERROR - KVM credentials unavailable\n' >&2
        return 1
    }

    while IFS= read -r LINE || [[ -n "$LINE" ]]; do
        NUMBER=$((NUMBER + 1))
        LINE="${LINE%$'\r'}"

        [[ "$LINE" =~ ^[[:space:]]*(#.*)?$ ]] && continue

        if [[ ! "$LINE" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
            printf 'ERROR - Invalid credentials syntax on line %d\n' \
                "$NUMBER" >&2
            return 1
        fi

        KEY="${BASH_REMATCH[2]}"
        VALUE="${BASH_REMATCH[3]}"

        if [[ "$VALUE" =~ ^\"(.*)\"[[:space:]]*$ ||
              "$VALUE" =~ ^\'(.*)\'[[:space:]]*$ ]]; then
            VALUE="${BASH_REMATCH[1]}"
        fi

        case "$KEY" in
            KVM_URL) KVM_URL="$VALUE" ;;
            KVM_USER) KVM_USER="$VALUE" ;;
            KVM_PASSWORD) KVM_PASSWORD="$VALUE" ;;
            KVM_PINNED_KEY) KVM_PINNED_KEY="$VALUE" ;;
            *)
                printf 'WARNING - Ignoring unknown credentials key on line %d\n' \
                    "$NUMBER" >&2
                ;;
        esac
    done < "$FILE"

    KVM_URL="${KVM_URL%/}"

    [[ -z "$KVM_PINNED_KEY" ||
       "$KVM_PINNED_KEY" =~ ^sha256//[A-Za-z0-9+/]{43}=$ ]] || {
        printf 'ERROR - Invalid KVM_PINNED_KEY\n' >&2
        return 1
    }
}

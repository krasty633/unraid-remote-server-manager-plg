#!/bin/bash

# Helper for the shutdown setup in the WebGUI.
#
#   shutdown-setup.sh key                    create the key if needed,
#                                            print the public key
#   shutdown-setup.sh scan <IP> <port>       print the host key
#   shutdown-setup.sh check <ID> <IP> <port> test the restricted login
#
# None of these can shut a server down.

set -euo pipefail
umask 077

RUNTIME="/run/remote-server-manager"

source "$(dirname -- "${BASH_SOURCE[0]}")/shutdown-ssh.sh"

create_key() {
    [[ ! -e "$RSM_SHUTDOWN_KEY" && ! -L "$RSM_SHUTDOWN_KEY" ]] || return 0

    [[ ! -L "$RSM_SECRETS_DIR" ]] || return 1
    mkdir -p -- "$RSM_SECRETS_DIR"

    TEMP=$(mktemp -d "$RUNTIME/.shutdown-setup.XXXXXX")

    ssh-keygen -q -t ed25519 -N "" \
        -C remote-server-manager-shutdown -f "$TEMP/key" >&2

    cp -- "$TEMP/key" "$RSM_SHUTDOWN_KEY.new"
    sync "$RSM_SHUTDOWN_KEY.new"
    mv -fT -- "$RSM_SHUTDOWN_KEY.new" "$RSM_SHUTDOWN_KEY"
    sync -f "$RSM_SECRETS_DIR"
}

TEMP=""

cleanup() {
    rsm_shutdown_close_key
    [[ -z "$TEMP" ]] || rm -rf -- "$TEMP"
}

trap cleanup EXIT

case "${1:-}" in
    key)
        create_key

        TEMP="${TEMP:-$(mktemp -d "$RUNTIME/.shutdown-setup.XXXXXX")}"
        cat -- "$RSM_SHUTDOWN_KEY" > "$TEMP/copy"
        ssh-keygen -y -P "" -f "$TEMP/copy" | awk '{ print $1, $2 }'
        ;;
    scan)
        ssh-keyscan -T 5 -p "$3" -t ed25519 -- "$2" 2>/dev/null |
            awk '$2 == "ssh-ed25519" { print $2, $3; exit }'
        ;;
    check)
        rsm_shutdown_open_key "$RUNTIME" || exit 69

        ANSWER=$(rsm_shutdown_ssh "$2" "$3" "$4" check)
        grep -Fxq rsm-ready <<< "$ANSWER" || exit 1
        ;;
    *)
        exit 64
        ;;
esac

#!/bin/bash

# SSH access for the remote shutdown.
#
# The key is only good for a forced command on the target (see
# include/shutdown-api.php): it answers "check" and "shutdown" and nothing
# else. Every connection requires the host key confirmed in the setup,
# stored under the server ID, so a changed IP address never reaches
# another machine.

RSM_SECRETS_DIR="/boot/config/plugins/remote.server.manager/secrets"
RSM_SHUTDOWN_KEY="$RSM_SECRETS_DIR/shutdown_key"
RSM_SHUTDOWN_HOSTS="$RSM_SECRETS_DIR/shutdown_known_hosts"
RSM_SHUTDOWN_KEY_COPY=""

# ssh refuses keys that others could read, and permissions on the flash
# drive depend on its file system. Use a protected copy in RAM.
rsm_shutdown_open_key() {
    local RUNTIME_DIR="${1:?Runtime directory required}"

    [[ -f "$RSM_SHUTDOWN_KEY" && ! -L "$RSM_SHUTDOWN_KEY" &&
       -f "$RSM_SHUTDOWN_HOSTS" && ! -L "$RSM_SHUTDOWN_HOSTS" ]] ||
        return 1

    RSM_SHUTDOWN_KEY_COPY=$(mktemp "$RUNTIME_DIR/.shutdown-key.XXXXXX") ||
        return 1

    chmod 600 "$RSM_SHUTDOWN_KEY_COPY" &&
        cat -- "$RSM_SHUTDOWN_KEY" > "$RSM_SHUTDOWN_KEY_COPY"
}

rsm_shutdown_close_key() {
    [[ -z "$RSM_SHUTDOWN_KEY_COPY" ]] ||
        rm -f -- "$RSM_SHUTDOWN_KEY_COPY"

    RSM_SHUTDOWN_KEY_COPY=""
}

# rsm_shutdown_ssh <server ID> <IP> <port> <check|shutdown>
#
# Exit codes: 255 connection failed or lost, 124/137 timed out,
# otherwise the exit code of the forced command.
rsm_shutdown_ssh() {
    timeout -k 5 30 ssh -F /dev/null -n -T -p "$3" \
        -i "$RSM_SHUTDOWN_KEY_COPY" \
        -o BatchMode=yes \
        -o IdentitiesOnly=yes \
        -o IdentityAgent=none \
        -o PreferredAuthentications=publickey \
        -o StrictHostKeyChecking=yes \
        -o HostKeyAlgorithms=ssh-ed25519 \
        -o HostKeyAlias="$1" \
        -o UserKnownHostsFile="$RSM_SHUTDOWN_HOSTS" \
        -o GlobalKnownHostsFile=/dev/null \
        -o UpdateHostKeys=no \
        -o ConnectTimeout=10 \
        -o ServerAliveInterval=5 \
        -o ServerAliveCountMax=3 \
        -o LogLevel=ERROR \
        "root@$2" "$4" 8>&- 9>&-
}

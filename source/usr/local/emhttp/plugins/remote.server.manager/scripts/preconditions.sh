#!/bin/bash

# Shared preconditions for power and KVM operations.
#
# Each check returns 0 when satisfied. Otherwise it sets RSM_REASON
# and returns the exit code that the launcher and the PHP API map
# to an HTTP error:
#   69  boot storage or persistent state unavailable
#   76  unresolved power operation (pending marker)
#   77  power management disabled

RSM_PRECONDITIONS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RSM_STATE_DIR="/boot/config/plugins/remote.server.manager/state"
RSM_PENDING="$RSM_STATE_DIR/server-start.pending"
RSM_POWER_MARKER="/run/remote-server-manager/power-enabled"
RSM_REASON=""

rsm_check_storage() {
    if ! mountpoint -q /boot; then
        RSM_REASON="Boot storage unavailable"
        return 69
    fi

    if [[ ! -d "$RSM_STATE_DIR" || -L "$RSM_STATE_DIR" ||
          ! -r "$RSM_STATE_DIR" || ! -w "$RSM_STATE_DIR" ||
          ! -x "$RSM_STATE_DIR" ]]; then
        RSM_REASON="Persistent state directory unavailable"
        return 69
    fi
}

rsm_check_no_pending() {
    if [[ -e "$RSM_PENDING" || -L "$RSM_PENDING" ]]; then
        RSM_REASON="Unresolved power operation exists"
        return 76
    fi
}

# Power management needs both the runtime marker and a valid
# persistent setting that enables it.
rsm_check_power() {
    if [[ ! -f "$RSM_POWER_MARKER" || -L "$RSM_POWER_MARKER" ]]; then
        RSM_REASON="Power management disabled"
        return 77
    fi

    if ! /usr/bin/php -d auto_prepend_file= \
            "$RSM_PRECONDITIONS_DIR/validate-power-settings.php"; then
        RSM_REASON="Persistent power management setting disabled or invalid"
        return 77
    fi
}

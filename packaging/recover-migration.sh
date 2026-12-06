#!/bin/bash
set -euo pipefail
umask 077

BACKUP="${1:?Usage: recover-migration.sh BACKUP-DIRECTORY}"

NAME="remote.server.manager"
PLUGIN="/usr/local/emhttp/plugins/$NAME"
CONFIG="/boot/config/plugins/$NAME"
RUNTIME="/run/remote-server-manager"
CACHE="/mnt/cache/.kvm"
PACKAGE="$NAME-0.5.0_dev-noarch-1"

echo "=== Remote Server Manager Migration Recovery ==="

mountpoint -q /mnt/cache
mountpoint -q /boot

[[ -d "$BACKUP/plugin" ]]
[[ -f "$BACKUP/SHA256SUMS" ]]

echo
echo "=== Backup Integrity ==="

(
    cd "$BACKUP"
    sha256sum -c SHA256SUMS > /dev/null
)

echo "PASS - Backup integrity"

echo
echo "=== Acquire Lifecycle Locks ==="

install -d -m 700 "$RUNTIME"

exec 8>>"$RUNTIME/worker.lock"
flock -n 8

exec 9>>"/var/lock/unraid2-control.lock"
flock -n 9

echo "PASS - Both locks acquired"

echo
echo "=== Safety Validation ==="

[[ ! -e "$RUNTIME/power-enabled" ]]
[[ ! -L "$RUNTIME/power-enabled" ]]

for MARKER in \
    server-start.pending \
    unraid2-start.pending \
    unraid2-stop.pending
do
    [[ ! -e "$CACHE/$MARKER" ]]
    [[ ! -L "$CACHE/$MARKER" ]]
done

echo "PASS - Safety validation"

echo
echo "=== Remove Native Package ==="

if [[ -f "/var/log/packages/$PACKAGE" ]]; then
    removepkg "$PACKAGE"
fi

[[ ! -e "/var/log/packages/$PACKAGE" ]]

echo
echo "=== Archive Native Registration ==="

RECOVERY="$BACKUP/recovery-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RECOVERY"

if [[ -f "/boot/config/plugins/$NAME.plg" ]]; then
    mv "/boot/config/plugins/$NAME.plg" "$RECOVERY/"
fi

if [[ -L "/var/log/plugins/$NAME.plg" ]]; then
    unlink "/var/log/plugins/$NAME.plg"
fi

echo
echo "=== Restore Previous Plugin ==="

mkdir -p "$PLUGIN"

rsync -a --delete \
    "$BACKUP/plugin/" "$PLUGIN/"

echo
echo "=== Verify Restored Plugin ==="

DIFF="$(rsync -rcni --delete \
    "$BACKUP/plugin/" "$PLUGIN/")"

[[ -z "$DIFF" ]]

grep -Fq 'Version 0.4.0-dev' \
    "$PLUGIN/RemoteServerManager.page"

echo "PASS - Previous plugin restored"

echo
echo "=== Persistent Configuration Check ==="

if cmp -s "$BACKUP/config/servers.json" "$CONFIG/servers.json"; then
    echo "PASS - Registry unchanged"
else
    echo "WARNING - Registry differs from backup"
    echo "Manual verification required"
fi

sync

echo
echo "SUCCESS - Migration recovery completed"
echo "Power management remains disabled"

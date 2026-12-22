#!/bin/bash
set -euo pipefail
umask 077

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager"
TEMPLATE="$REPO/packaging/remote.server.manager.plg.in"
VERSION="$(tr -d '[:space:]' < "$REPO/VERSION")"
PACKAGE="remote.server.manager-$VERSION-noarch-1.txz"

TEST="$(mktemp -d /tmp/rsm-lifecycle.XXXXXX)"
trap 'rm -rf -- "$TEST"' EXIT

export TEST
export PATH="$TEST/bin:$PATH"

mkdir -p "$TEST/bin" "$TEST/fixtures"

export VERSION

PLG="$TEST/fixtures/remote.server.manager.plg"

printf '%s\n' "isolated lifecycle test package" \
    > "$TEST/fixtures/$PACKAGE"

CHECKSUM=$(sha256sum "$TEST/fixtures/$PACKAGE" | awk '{print $1}')

sed \
    -e "s|@VERSION@|$VERSION|g" \
    -e "s|@PACKAGE@|$PACKAGE|g" \
    -e "s|@PACKAGE_ID@|${PACKAGE%.txz}|g" \
    -e "s|@SHA256@|$CHECKSUM|g" \
    "$TEMPLATE" > "$PLG"

cp "$SOURCE/scripts/validate-power-settings.php" \
    "$TEST/fixtures/validate-power-settings.php"

sed \
    -e "s|/boot/config/plugins/remote.server.manager/settings.json|$TEST/boot/config/plugins/remote.server.manager/settings.json|g" \
    -e "s|'/boot'|'$TEST/boot'|g" \
    "$SOURCE/include/settings.php" \
    > "$TEST/fixtures/settings.php"

grep -Fq "$TEST/boot/config/plugins/remote.server.manager/settings.json" \
    "$TEST/fixtures/settings.php"

grep -Fq "string \$mountpoint = '$TEST/boot'" \
    "$TEST/fixtures/settings.php"

grep -Fq "__DIR__ . '/../include/settings.php'" \
    "$TEST/fixtures/validate-power-settings.php"

if grep -En \
    "['\"]/(boot|run|mnt|usr/local/emhttp)/" \
    "$TEST/fixtures/settings.php" \
    "$TEST/fixtures/validate-power-settings.php"
then
    echo "FAIL - Production path in settings fixture"
    exit 1
fi

for FILE in settings validate-power-settings; do
    /usr/bin/php -d auto_prepend_file= \
        -l "$TEST/fixtures/$FILE.php"
done

echo "PASS - Current descriptor and settings fixtures prepared"

PASS=0
FAIL=0

echo "=== Remote Server Manager Lifecycle Tests ==="

/usr/bin/php -d auto_prepend_file= -r '
    $xml = simplexml_load_file(
        $argv[1],
        SimpleXMLElement::class,
        LIBXML_NONET | LIBXML_NOCDATA
    );

    if ($xml === false) exit(1);

    $downloads = 0;

    foreach ($xml->FILE as $file) {
        if (!isset($file->INLINE)) {
            if ((string) $file["Name"] !== "/boot/config/plugins/remote.server.manager/" . $argv[3] ||
                !str_starts_with((string) $file->URL, "https://github.com/") ||
                !str_ends_with((string) $file->URL, "/" . $argv[3]) ||
                !preg_match("/^[a-f0-9]{64}$/D", (string) $file->SHA256)) {
                exit(1);
            }

            $downloads++;
            continue;
        }

        $method = (string) $file["Method"] ?: "install";

        if (!in_array($method, ["install", "remove"], true)) {
            exit(1);
        }

        $script = strtr((string) $file->INLINE, [
            "/boot" => $argv[2] . "/boot",
            "/run/remote-server-manager" => $argv[2] . "/runtime",
            "/usr/local/emhttp/plugins" => $argv[2] . "/plugins",
            "/var/log/plugins/" => $argv[2] . "/registrations/",
            "/var/log/packages/" => $argv[2] . "/packages/",
            "/proc/" => $argv[2] . "/proc/",
            "local pid=\"\$PPID\"" => "local pid=\"100\""
        ]);

        if (file_put_contents(
            $argv[2] . "/" . $method . ".sh",
            $script
        ) === false) exit(1);
    }

    if ($downloads !== 1 ||
        !str_starts_with((string) $xml["pluginURL"], "https://github.com/") ||
        !str_ends_with((string) $xml["pluginURL"], "/remote.server.manager.plg")) {
        exit(1);
    }
' "$PLG" "$TEST" "$PACKAGE"

bash -n "$TEST/install.sh"
bash -n "$TEST/remove.sh"

echo "PASS - Lifecycle script extraction and download descriptor"

echo "=== Isolation Validation ==="

for METHOD in install remove; do
    SCRIPT="$TEST/$METHOD.sh"

    grep -Fxq "RUNTIME=\"$TEST/runtime\"" "$SCRIPT"
    grep -Fq "CONTROL_LOCK=\"\$RUNTIME/management.lock\"" "$SCRIPT"
    grep -Fxq "PERSISTENT=\"$TEST/boot/config/plugins/\$NAME\"" "$SCRIPT"

    if grep -En \
        '"/boot|/mnt/cache|/mnt/remotes|"/run/remote-server-manager|"/usr/local/emhttp/plugins|/var/lock/unraid2-control.lock|"/var/log/packages|"/var/log/plugins|"/proc/' \
        "$SCRIPT"
    then
        echo "FAIL - Production path detected"
        exit 1
    fi
done

[[ "$(command -v upgradepkg)" == "$TEST/bin/upgradepkg" ]] || {
    # Package manager mocks are created below.
    [[ ! -e "$TEST/bin/upgradepkg" ]]
}

echo "PASS - Lifecycle paths isolated"

cat > "$TEST/bin/mountpoint" <<'MOCK'
#!/bin/bash

case "${*: -1}" in
    "$TEST/boot")
        [[ ! -e "$TEST/boot-unavailable" ]]
        ;;
    "$TEST/cache")
        [[ ! -e "$TEST/cache-unavailable" ]]
        ;;
    *)
        exit 99
        ;;
esac
MOCK

cat > "$TEST/bin/upgradepkg" <<'MOCK'
#!/bin/bash
set -euo pipefail

echo install >> "$TEST/package-calls"

for LOCK in "$TEST/runtime/worker.lock" "$TEST/runtime/management.lock"; do
    RC=0
    flock -s -n -E 99 "$LOCK" true || RC=$?
    if [[ "$RC" -ne 99 ]]; then
        echo "ERROR - Lifecycle lock not held: $LOCK" >&2
        exit 98
    fi
done

[[ ! -e "$TEST/package-failure" ]] || exit 42

# Unraid's upgradepkg skips a package it takes for older, without error.
if [[ -e "$TEST/package-skipped" ]]; then
    echo "Skipping package (newer version already installed)"
    exit 0
fi

PLUGIN="$TEST/plugins/remote.server.manager"

mkdir -p "$PLUGIN/scripts" "$PLUGIN/include"

cp "$TEST/fixtures/settings.php" \
    "$PLUGIN/include/settings.php"

cp "$TEST/fixtures/validate-power-settings.php" \
    "$PLUGIN/scripts/validate-power-settings.php"

if [[ -e "$TEST/missing-validator" ]]; then
    rm "$PLUGIN/scripts/validate-power-settings.php"
fi

if [[ -e "$TEST/missing-settings-module" ]]; then
    rm "$PLUGIN/include/settings.php"
fi

echo "Version $VERSION" > "$PLUGIN/RemoteServerManager.page"
if [[ ! -e "$TEST/missing-readme" ]]; then
    echo "**Remote Server Manager**" > "$PLUGIN/README.md"
fi

if [[ -e "$TEST/create-safety-symlink" ]]; then
    ln -s nonexistent "$TEST/runtime/power-enabled"
fi

touch "$PLUGIN/scripts/launcher.sh"
touch "$PLUGIN/scripts/worker.sh"

chmod 755 \
    "$PLUGIN/scripts/launcher.sh" \
    "$PLUGIN/scripts/worker.sh"
MOCK

cat > "$TEST/bin/removepkg" <<'MOCK'
#!/bin/bash
set -euo pipefail

echo remove >> "$TEST/package-calls"

for LOCK in "$TEST/runtime/worker.lock" "$TEST/runtime/management.lock"; do
    RC=0
    flock -s -n -E 99 "$LOCK" true || RC=$?
    if [[ "$RC" -ne 99 ]]; then
        echo "ERROR - Lifecycle lock not held: $LOCK" >&2
        exit 98
    fi
done

[[ ! -e "$TEST/package-failure" ]] || exit 42

rm -rf -- "$TEST/plugins/remote.server.manager"
MOCK

chmod 755 "$TEST/bin/"*

for COMMAND in mountpoint upgradepkg removepkg; do
    [[ "$(command -v "$COMMAND")" == "$TEST/bin/$COMMAND" ]]
done

echo "PASS - Lifecycle command mocks verified"

reset_case() {
    rm -rf -- \
        "$TEST/runtime" \
        "$TEST/cache" \
        "$TEST/boot" \
        "$TEST/plugins"

    rm -f -- \
        "$TEST/runtime/management.lock" \
        "$TEST/cache-unavailable" \
        "$TEST/boot-unavailable" \
        "$TEST/package-failure" \
        "$TEST/package-skipped" \
        "$TEST/missing-readme" \
        "$TEST/create-safety-symlink" \
        "$TEST/missing-validator" \
        "$TEST/missing-settings-module" \
        "$TEST/package-calls"

    mkdir -p \
        "$TEST/runtime" \
        "$TEST/boot/config/plugins/remote.server.manager/state" \
        "$TEST/boot/config/plugins/remote.server.manager/secrets" \
        "$TEST/boot/config/plugins/remote.server.manager" \
        "$TEST/plugins"

    rm -rf -- "$TEST/proc" "$TEST/registrations" "$TEST/packages"
    mkdir -p "$TEST/proc/100" "$TEST/proc/200" "$TEST/registrations" "$TEST/packages"
    printf "%s\0" /bin/bash > "$TEST/proc/100/cmdline"
    printf "PPid:\t1\n" > "$TEST/proc/100/status"
    echo "history-test-data" > "$TEST/runtime/last-power.json"

    cp "$TEST/fixtures/$PACKAGE" \
        "$TEST/boot/config/plugins/remote.server.manager/"

    echo "registry-test-data" > \
        "$TEST/boot/config/plugins/remote.server.manager/servers.json"

    echo "credentials-test-data" > \
        "$TEST/boot/config/plugins/remote.server.manager/secrets/credentials.conf"
}

run_case() {
    local NAME="$1"
    local METHOD="$2"
    local EXPECTED="$3"
    local CALLS="$4"
    local EXPECTED_ERROR="${5:-}"
    local RC=0
    local ACTUAL_CALLS=0

    bash "$TEST/$METHOD.sh" > "$TEST/output.log" 2>&1 || RC=$?

    if [[ -f "$TEST/package-calls" ]]; then
        ACTUAL_CALLS="$(wc -l < "$TEST/package-calls")"
    fi

    if [[ "$RC" -eq "$EXPECTED" &&
          "$ACTUAL_CALLS" -eq "$CALLS" ]] &&
       { [[ -z "$EXPECTED_ERROR" ]] ||
         grep -Fq -- "$EXPECTED_ERROR" "$TEST/output.log"; }; then
        echo "PASS - $NAME"
        PASS=$((PASS + 1))
    else
        echo "FAIL - $NAME"
        echo "  Expected exit: $EXPECTED"
        echo "  Actual exit:   $RC"
        echo "  Expected package calls: $CALLS"
        echo "  Actual package calls:   $ACTUAL_CALLS"
        cat "$TEST/output.log"
        FAIL=$((FAIL + 1))
    fi
}

check_state() {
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

for METHOD in install remove; do

    echo
    echo "=== $METHOD Safety Tests ==="

    reset_case
    (
        flock -n 8
        run_case "$METHOD: Worker lock held" "$METHOD" 1 0
        echo "$PASS $FAIL" > "$TEST/counters"
    ) 8>>"$TEST/runtime/worker.lock"
    read -r PASS FAIL < "$TEST/counters"

    reset_case
    (
        flock -n 9
        run_case "$METHOD: KVM lock held" "$METHOD" 1 0
        echo "$PASS $FAIL" > "$TEST/counters"
    ) 9>>"$TEST/runtime/management.lock"
    read -r PASS FAIL < "$TEST/counters"

    reset_case
    touch "$TEST/runtime/power-enabled"
    run_case "$METHOD: Active power management suspended" "$METHOD" 0 1
    check_state "$METHOD: Runtime marker removed" \
        test ! -e "$TEST/runtime/power-enabled"

    reset_case
    ln -s nonexistent "$TEST/runtime/power-enabled"
    run_case "$METHOD: Dangling runtime marker removed" "$METHOD" 0 1
    check_state "$METHOD: Dangling marker gone" \
        test ! -L "$TEST/runtime/power-enabled"

    reset_case
    echo "pending-test-data" > \
        "$TEST/boot/config/plugins/remote.server.manager/state/server-start.pending"
    run_case "$METHOD: Pending operation does not block" "$METHOD" 0 1 \
        "Unresolved power operation"
    check_state "$METHOD: Pending marker preserved" \
        grep -Fxq "pending-test-data" \
        "$TEST/boot/config/plugins/remote.server.manager/state/server-start.pending"

    reset_case
    touch "$TEST/package-failure"
    run_case "$METHOD: Package manager failure" "$METHOD" 42 1

done

echo
echo "=== Persistent State Tests ==="

STATE_DIR="$TEST/boot/config/plugins/remote.server.manager/state"

reset_case
rmdir "$STATE_DIR"
run_case "Install: Missing state directory created" install 0 1
check_state "Install: State directory exists" test -d "$STATE_DIR"

reset_case
mv "$STATE_DIR" "$STATE_DIR.real"
ln -s "$STATE_DIR.real" "$STATE_DIR"
run_case "Install: Symlinked state directory rejected" \
    install 1 0 "Persistent state directory unavailable"

reset_case
rmdir "$STATE_DIR"
run_case "Remove: Missing state directory" remove 0 1

reset_case
mkdir "$STATE_DIR/server-start.pending"
run_case "Install: Directory pending marker reported" \
    install 0 1 "Unresolved power operation"

echo
echo "=== Upgrade Tests ==="

reset_case
touch "$TEST/packages/remote.server.manager-0.5.1_dev-noarch-1"
run_case "Install: Upgrade over older package" install 0 1

reset_case
mkdir -p "$TEST/plugins/remote.server.manager"
echo "Version 0.5.1-dev" > \
    "$TEST/plugins/remote.server.manager/RemoteServerManager.page"
run_case "Install: Upgrade over older plugin directory" install 0 1

reset_case
OLD_PACKAGE="$TEST/boot/config/plugins/remote.server.manager/remote.server.manager-0.5.1_dev-noarch-1.txz"
touch "$OLD_PACKAGE"
run_case "Install: Outdated cached package" install 0 1
check_state "Install: Outdated cached package removed" test ! -e "$OLD_PACKAGE"
check_state "Install: Current package kept" \
    test -f "$TEST/boot/config/plugins/remote.server.manager/$PACKAGE"

previous_version() {
    reset_case
    mkdir -p "$TEST/plugins/remote.server.manager/scripts"
    echo "Version 2026.01.01" > \
        "$TEST/plugins/remote.server.manager/RemoteServerManager.page"
    echo "**Remote Server Manager**" > \
        "$TEST/plugins/remote.server.manager/README.md"
    touch "$TEST/plugins/remote.server.manager/scripts/"{launcher,worker}.sh
    chmod 755 "$TEST/plugins/remote.server.manager/scripts/"*.sh
    touch "$OLD_PACKAGE"
}

previous_version
touch "$TEST/package-skipped" "$TEST/runtime/power-enabled"
run_case "Install: Skipped package reported" install 1 1 "was not installed"
check_state "Install: Power management kept after a skipped package" \
    test -f "$TEST/runtime/power-enabled"
check_state "Install: Previous package kept after a skipped package" \
    test -f "$OLD_PACKAGE"

previous_version
touch "$TEST/package-skipped"
run_case "Install: Skipped package, power management off" install 1 1
check_state "Install: Power management stays off" \
    test ! -e "$TEST/runtime/power-enabled"

previous_version
touch "$TEST/missing-validator" "$TEST/runtime/power-enabled"
run_case "Install: Broken new version" install 1 1
check_state "Install: Power management off with a broken version" \
    test ! -e "$TEST/runtime/power-enabled"

echo
echo "=== Installation Specific Tests ==="

reset_case
touch "$TEST/boot-unavailable"
run_case "Install: Boot unavailable" install 1 0

reset_case
touch "$TEST/cache-unavailable"
mkdir -p "$TEST/plugins/remote.server.manager"
echo "Version $VERSION" > \
    "$TEST/plugins/remote.server.manager/RemoteServerManager.page"
touch "$TEST/packages/${PACKAGE%.txz}"
run_case "Install: Same version without cache" install 0 1

reset_case
touch "$TEST/cache-unavailable"
run_case "Install: Live fresh installation without cache" install 0 1

reset_case
rm "$TEST/boot/config/plugins/remote.server.manager/$PACKAGE"
run_case "Install: Missing package" install 1 0

reset_case
echo "corrupted" >> \
    "$TEST/boot/config/plugins/remote.server.manager/$PACKAGE"
run_case "Install: Invalid SHA256" install 1 0

reset_case
run_case "Install: Normal installation" install 0 1

echo
echo "=== Removal Specific Tests ==="

reset_case
touch "$TEST/cache-unavailable"
run_case "Remove: Cache unavailable" remove 0 1

reset_case
mkdir -p "$TEST/plugins/remote.server.manager"
run_case "Remove: Normal removal" remove 0 1

echo
echo "=== Persistent Data Validation ==="

if [[ "$(cat "$TEST/boot/config/plugins/remote.server.manager/servers.json")" == "registry-test-data" &&
      "$(cat "$TEST/boot/config/plugins/remote.server.manager/secrets/credentials.conf")" == "credentials-test-data" &&
      -f "$TEST/boot/config/plugins/remote.server.manager/$PACKAGE" &&
      ! -e "$TEST/plugins/remote.server.manager" ]]; then
    echo "PASS - Persistent data preserved after removal"
    PASS=$((PASS + 1))
else
    echo "FAIL - Persistent data validation"
    FAIL=$((FAIL + 1))
fi

echo

reset_case
touch "$TEST/boot-unavailable"
run_case "Remove: Boot storage unavailable" remove 0 1

echo
echo "=== Runtime History Preservation ==="

for METHOD in install remove; do
    reset_case
    run_case "$METHOD: History lifecycle" "$METHOD" 0 1

    if [[ "$(cat "$TEST/runtime/last-power.json")" == "history-test-data" ]]; then
        echo "PASS - $METHOD: History preserved"
        PASS=$((PASS + 1))
    else
        echo "FAIL - $METHOD: History modified"
        FAIL=$((FAIL + 1))
    fi
done

echo
echo "=== Post-Installation Verification Tests ==="

reset_case
touch "$TEST/missing-readme"
run_case "Install: Missing README after upgrade" \
    install 1 1 "Plugin metadata missing"

reset_case
touch "$TEST/create-safety-symlink"
run_case "Install: Safety symlink after upgrade" \
    install 1 1 "Power management unexpectedly enabled"

echo
echo "=== Persistent Power Settings Lifecycle Tests ==="

SETTINGS="$TEST/boot/config/plugins/remote.server.manager/settings.json"
POWER_MARKER="$TEST/runtime/power-enabled"
PENDING="$TEST/boot/config/plugins/remote.server.manager/state/server-start.pending"

write_settings() {
    printf '{"schema_version":1,"power_enabled":%s}\n' \
        "$1" > "$SETTINGS"
    chmod 600 "$SETTINGS"
}

assert_power_state() {
    local EXPECTED="$1"

    if [[ "$EXPECTED" == "ENABLED" ]]; then
        [[ -f "$POWER_MARKER" && ! -L "$POWER_MARKER" ]]
        [[ "$(stat -c '%a' "$POWER_MARKER")" == "600" ]]
    else
        [[ ! -e "$POWER_MARKER" && ! -L "$POWER_MARKER" ]]
    fi
}

for CONTEXT in Install; do

    reset_case

    write_settings true
    BEFORE=$(sha256sum "$SETTINGS")

    run_case "$CONTEXT: Enabled settings restored" \
        install 0 1 "Power management: ENABLED"

    assert_power_state ENABLED
    [[ "$(sha256sum "$SETTINGS")" == "$BEFORE" ]]

    reset_case

    write_settings false
    BEFORE=$(sha256sum "$SETTINGS")

    run_case "$CONTEXT: Disabled settings respected" \
        install 0 1 "Power management: DISABLED"

    assert_power_state DISABLED
    [[ "$(sha256sum "$SETTINGS")" == "$BEFORE" ]]

    reset_case

    run_case "$CONTEXT: Missing settings remain disabled" \
        install 0 1 "Power management: DISABLED"

    assert_power_state DISABLED
    [[ ! -e "$SETTINGS" && ! -L "$SETTINGS" ]]

    reset_case

    printf 'invalid-json\n' > "$SETTINGS"
    BEFORE=$(sha256sum "$SETTINGS")

    run_case "$CONTEXT: Invalid JSON remains disabled" \
        install 0 1 "Power management: DISABLED"

    assert_power_state DISABLED
    [[ "$(sha256sum "$SETTINGS")" == "$BEFORE" ]]

    reset_case

    printf '{"schema_version":2,"power_enabled":true}\n' \
        > "$SETTINGS"

    run_case "$CONTEXT: Unsupported schema remains disabled" \
        install 0 1 "Power management: DISABLED"

    assert_power_state DISABLED

    reset_case

    printf '{"schema_version":1,"power_enabled":"true"}\n' \
        > "$SETTINGS"

    run_case "$CONTEXT: Invalid setting type remains disabled" \
        install 0 1 "Power management: DISABLED"

    assert_power_state DISABLED

    reset_case

    write_settings true
    mv "$SETTINGS" "$TEST/settings-target.json"
    ln -s "$TEST/settings-target.json" "$SETTINGS"

    BEFORE=$(sha256sum "$TEST/settings-target.json")

    run_case "$CONTEXT: Settings symlink remains disabled" \
        install 0 1 "Power management: DISABLED"

    assert_power_state DISABLED
    [[ -L "$SETTINGS" ]]
    [[ "$(sha256sum "$TEST/settings-target.json")" == "$BEFORE" ]]

    reset_case

    ln -s nonexistent "$SETTINGS"

    run_case "$CONTEXT: Dangling settings symlink remains disabled" \
        install 0 1 "Power management: DISABLED"

    assert_power_state DISABLED
    [[ -L "$SETTINGS" ]]
    [[ "$(readlink "$SETTINGS")" == "nonexistent" ]]

done

reset_case
write_settings true
printf 'pending-test-data\n' > "$PENDING"

BEFORE=$(sha256sum "$SETTINGS" "$PENDING")

run_case "Install: Pending operation prevents restoration" \
    install 0 1 "Power management: DISABLED"

assert_power_state DISABLED
[[ "$(sha256sum "$SETTINGS" "$PENDING")" == "$BEFORE" ]]

reset_case
write_settings true
rmdir "$(dirname "$PENDING")"

run_case "Install: Recreated state directory allows restoration" \
    install 0 1 "Power management: ENABLED"

assert_power_state ENABLED

reset_case
write_settings true
touch "$TEST/runtime/power-enabled"

run_case "Install: Update keeps enabled power management" \
    install 0 1 "Power management: ENABLED"

assert_power_state ENABLED

reset_case
write_settings true
touch "$TEST/boot-unavailable"

run_case "Install: Storage unavailable with enabled settings" \
    install 1 0

assert_power_state DISABLED

reset_case
write_settings true
touch "$TEST/missing-validator"

run_case "Install: Missing settings validator" \
    install 1 1 "Power settings validator unavailable"

assert_power_state DISABLED

reset_case
write_settings true
touch "$TEST/missing-settings-module"

run_case "Install: Missing settings module" \
    install 1 1 "Settings module unavailable"

assert_power_state DISABLED

for VALUE in true false; do

    reset_case
    write_settings "$VALUE"
    BEFORE=$(sha256sum "$SETTINGS")

    run_case "Remove: Persistent setting $VALUE preserved" \
        remove 0 1

    assert_power_state DISABLED
    [[ "$(sha256sum "$SETTINGS")" == "$BEFORE" ]]

    rm -f "$TEST/package-calls"

    if [[ "$VALUE" == "true" ]]; then
        EXPECTED_STATE="ENABLED"
    else
        EXPECTED_STATE="DISABLED"
    fi

    run_case "Reinstall: Persistent setting $VALUE restored" \
        install 0 1 "Power management: $EXPECTED_STATE"

    assert_power_state "$EXPECTED_STATE"
    [[ "$(sha256sum "$SETTINGS")" == "$BEFORE" ]]

done

echo
echo "=== Test Summary ==="
echo "Passed: $PASS"
echo "Failed: $FAIL"
echo "Total:  $((PASS + FAIL))"

[[ "$FAIL" -eq 0 ]]

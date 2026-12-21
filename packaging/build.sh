#!/bin/bash

set -euo pipefail
umask 022

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

NAME="remote.server.manager"

# The VERSION file is the only place the version is maintained.
PLUGIN_VERSION="$(tr -d '[:space:]' < "$REPO/VERSION")"

[[ "$PLUGIN_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-z0-9]+)?$ ]] || {
    echo "ERROR - Invalid version in VERSION: $PLUGIN_VERSION"
    exit 1
}

# Slackware package versions cannot contain dashes.
VERSION="${PLUGIN_VERSION//-/_}"
ARCH="noarch"
BUILD="1"

PLUGIN_PATH="usr/local/emhttp/plugins/$NAME"
SOURCE="$REPO/source/$PLUGIN_PATH"
DIST="$REPO/dist"

PACKAGE="$NAME-$VERSION-$ARCH-$BUILD.txz"

STAGE=$(mktemp -d /tmp/rsm-package.XXXXXX)
trap 'rm -rf -- "$STAGE"' EXIT

echo "=== Build Environment ==="
echo "Package: $PACKAGE"
echo "Staging: $STAGE"

[[ -d "$SOURCE" ]]
[[ -f "$SOURCE/RemoteServerManager.page" ]]

mkdir -p "$STAGE/$PLUGIN_PATH"
mkdir -p "$STAGE/install"
mkdir -p "$DIST"

echo
echo "=== Stage Plugin Files ==="

git -C "$REPO/source" ls-files -z -- "$PLUGIN_PATH" |
    rsync -a --from0 --files-from=- \
        "$REPO/source/" "$STAGE/"

sed -i "s/@VERSION@/$PLUGIN_VERSION/g" \
    "$STAGE/$PLUGIN_PATH/RemoteServerManager.page"

grep -Fq "Version $PLUGIN_VERSION" \
    "$STAGE/$PLUGIN_PATH/RemoteServerManager.page"

if grep -rFq "@VERSION@" "$STAGE"; then
    echo "ERROR - Unreplaced version placeholder"
    exit 1
fi

echo
echo "=== Package Safety Validation ==="

UNEXPECTED=$(find "$STAGE" -type l -print -quit)

if [[ -n "$UNEXPECTED" ]]; then
    echo "ERROR - Unexpected symbolic link: $UNEXPECTED"
    exit 1
fi

UNEXPECTED=$(find "$STAGE" -type f \
    ! -name '*.page' \
    ! -name '*.php' \
    ! -name '*.js' \
    ! -name '*.css' \
    ! -name 'README.md' \
    ! -name '*.sh' \
    -print -quit)

if [[ -n "$UNEXPECTED" ]]; then
    echo "ERROR - Unexpected file type: $UNEXPECTED"
    exit 1
fi

UNEXPECTED=$(find "$STAGE" ! -type d ! -type f -print -quit)

if [[ -n "$UNEXPECTED" ]]; then
    echo "ERROR - Unexpected special file: $UNEXPECTED"
    exit 1
fi

[[ ! -e "$STAGE/boot" ]]
[[ ! -e "$STAGE/mnt" ]]
[[ ! -e "$STAGE/run" ]]

echo "PASS - Package contains plugin source only"

echo
echo "=== Normalize Permissions ==="

chown -R root:root "$STAGE"

find "$STAGE" -type d -exec chmod 755 {} +
find "$STAGE" -type f -exec chmod 644 {} +
find "$STAGE" -type f -name '*.sh' -exec chmod 755 {} +

echo
echo "=== Package Metadata ==="

cat > "$STAGE/install/slack-desc" <<'DESC'
remote.server.manager: remote.server.manager (Remote Server Manager)
remote.server.manager:
remote.server.manager: Native Unraid plugin for remote server management.
remote.server.manager:
remote.server.manager: Multi-server registry and network monitoring.
remote.server.manager: KVM switching and controlled remote server startup.
remote.server.manager: Configuration revision and operation safety checks.
remote.server.manager:
remote.server.manager: Persistent configuration is managed separately.
remote.server.manager:
remote.server.manager:
DESC

echo
echo "=== Create Package ==="

(
    cd "$STAGE"
    makepkg -l n -c n "$DIST/$PACKAGE"
)

echo
echo "=== Package Integrity ==="

xz -t "$DIST/$PACKAGE"

(
    cd "$DIST"
    sha256sum "$PACKAGE" > "$PACKAGE.sha256"
    sha256sum -c "$PACKAGE.sha256"
)

echo
echo "=== Build Artifacts ==="

ls -lh "$DIST/$PACKAGE" "$DIST/$PACKAGE.sha256"

echo
echo "SUCCESS - Package build completed"

echo
echo "=== Generate Plugin Descriptor ==="

PACKAGE_ID="${PACKAGE%.txz}"
CHECKSUM="$(sha256sum "$DIST/$PACKAGE" | awk '{print $1}')"

sed \
    -e "s/@VERSION@/$PLUGIN_VERSION/g" \
    -e "s/@PACKAGE@/$PACKAGE/g" \
    -e "s/@PACKAGE_ID@/$PACKAGE_ID/g" \
    -e "s/@SHA256@/$CHECKSUM/g" \
    "$REPO/packaging/remote.server.manager.plg.in" \
    > "$DIST/$NAME.plg"

echo
echo "=== Validate Plugin Descriptor ==="

/usr/bin/php -d auto_prepend_file= -r '
    libxml_use_internal_errors(true);

    $xml = simplexml_load_file(
        $argv[1],
        SimpleXMLElement::class,
        LIBXML_NONET | LIBXML_NOCDATA
    );

    if ($xml === false) {
        foreach (libxml_get_errors() as $error) {
            fwrite(STDERR, $error->message);
        }
        exit(1);
    }

    echo "Name: " . $xml["name"] . PHP_EOL;
    echo "Version: " . $xml["version"] . PHP_EOL;
    echo "Launch: " . $xml["launch"] . PHP_EOL;
    echo "Lifecycle scripts: " . count($xml->FILE) . PHP_EOL;
    echo "PASS - XML validation" . PHP_EOL;
' "$DIST/$NAME.plg"

echo
echo "=== Distribution Artifacts ==="

ls -lh \
    "$DIST/$PACKAGE" \
    "$DIST/$PACKAGE.sha256" \
    "$DIST/$NAME.plg"

echo
echo "SUCCESS - Plugin distribution build completed"

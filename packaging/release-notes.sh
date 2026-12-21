#!/bin/bash

# Print the CHANGELOG.md section for a version, for release notes.
# Usage: packaging/release-notes.sh <version>

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:?Version required}"

NOTES=$(awk -v version="$VERSION" '
    /^## \[/ {
        if (found) exit
        found = (index($0, "[" version "]") > 0 ||
                 index($0, "- " version) > 0)
        next
    }
    found { print }
' "$REPO/CHANGELOG.md")

if [[ -z "${NOTES//[[:space:]]/}" ]]; then
    NOTES="See CHANGELOG.md."
fi

printf '%s\n' "$NOTES"
cat <<INSTALL

### Install

In Unraid, open *Plugins > Install Plugin* and enter:

    https://github.com/krasty633/unraid-remote-server-manager-plg/releases/latest/download/remote.server.manager.plg

This works only while the repository or its releases are public.
Otherwise copy both files to
\`/boot/config/plugins/remote.server.manager/\` and install the
\`.plg\` from there.
INSTALL

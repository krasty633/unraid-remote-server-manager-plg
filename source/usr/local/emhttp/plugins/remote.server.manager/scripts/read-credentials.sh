#!/bin/bash

# Print the parsed KVM credentials NUL-separated for the settings API:
# URL, user, password, pinned key.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "$SCRIPT_DIR/credentials.sh"
load_kvm_credentials "${1:?Credentials file required}"

printf '%s\0' "$KVM_URL" "$KVM_USER" "$KVM_PASSWORD" "$KVM_PINNED_KEY"

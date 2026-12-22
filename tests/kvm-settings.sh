#!/bin/bash

# KVM connection settings against a local HTTPS server with a
# self-signed certificate, using the real curl.

set -euo pipefail
umask 077

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$REPO/source/usr/local/emhttp/plugins/remote.server.manager"

TEST="$(mktemp -d /tmp/rsm-kvm-settings.XXXXXX)"
SERVER=""

stop_server() {
    [[ -z "$SERVER" ]] || kill "$SERVER" 2>/dev/null || true
    [[ -z "$SERVER" ]] || wait "$SERVER" 2>/dev/null || true
    SERVER=""
}

trap 'stop_server; rm -rf -- "$TEST"' EXIT

unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY

mkdir -p "$TEST/runtime" "$TEST/config/state"
cp -a "$SOURCE/include" "$SOURCE/scripts" "$TEST/"

find "$TEST/include" "$TEST/scripts" -type f -exec sed -i \
    -e "s|/run/remote-server-manager|$TEST/runtime|g" \
    -e "s|/boot/config/plugins/remote.server.manager|$TEST/config|g" \
    -e "s|'/boot'|'/'|g" {} +

if grep -rEn "/run/remote-server-manager|/boot/config" \
    "$TEST/include" "$TEST/scripts"; then
    echo "FAIL - Production path detected"
    exit 1
fi

cat > "$TEST/api.php" <<'PHP'
<?php

declare(strict_types=1);

function respond(array $data, int $code = 200): never
{
    echo json_encode(['http_code' => $code] + $data, JSON_UNESCAPED_SLASHES);
    exit;
}

require __DIR__ . '/include/kvm-settings-api.php';

$_POST = json_decode($argv[2] ?? '{}', true);

match ($argv[1]) {
    'get' => kvmSettingsGet(),
    'test' => kvmSettingsTest(),
    'save' => kvmSettingsSave()
};
PHP

cat > "$TEST/server.js" <<'JS'
'use strict';

const fs = require('node:fs');
const https = require('node:https');
const [dir, cert, port] = process.argv.slice(2);

https.createServer({
    key: fs.readFileSync(`${dir}/${cert}.key`),
    cert: fs.readFileSync(`${dir}/${cert}.crt`)
}, (request, response) => {
    let body = '';

    request.on('data', chunk => { body += chunk; });
    request.on('end', () => {
        fs.appendFileSync(`${dir}/requests`, request.url + '\n');

        const reply = (code, data) => {
            response.writeHead(code);
            response.end(JSON.stringify(data));
        };

        if (request.url === '/api/auth/login') {
            const password = fs.readFileSync(`${dir}/password`, 'utf8');
            const good = body.includes(`name="passwd"\r\n\r\n${password}\r\n`);
            reply(good ? 200 : 403,
                { ok: good, result: { token: 'mock-token' } });
        } else if (request.url === '/api/auth/logout') {
            reply(200, { ok: true });
        } else if (request.url === '/api/switch') {
            const ports = fs.existsSync(`${dir}/no-ports`)
                ? [] : [{ channel: 0, id: '1.1', name: 'NAS' }];
            reply(200, { ok: true, result: {
                summary: { active_port: 0, active_id: '1.1', synced: true },
                model: { ports },
                video: { links: [true] },
                usb_otg: { links: [true] }
            } });
        } else {
            reply(200, {});
        }
    });
}).listen(Number(port), '127.0.0.1', function () {
    fs.writeFileSync(`${dir}/port`, String(this.address().port));
});
JS

for CERT in first second; do
    openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
        -subj "/CN=$CERT-kvm" \
        -keyout "$TEST/$CERT.key" -out "$TEST/$CERT.crt" 2>/dev/null
done

start_server() {
    rm -f "$TEST/port"
    node "$TEST/server.js" "$TEST" "$1" "$2" &
    SERVER=$!

    for _ in {1..100}; do
        [[ ! -s "$TEST/port" ]] || return 0
        sleep 0.1
    done

    echo "FAIL - Test server did not start"
    exit 1
}

PASS=0

check() {
    local NAME="$1"
    local RESPONSE="$2"
    local FILTER="$3"

    if ! jq -e "$FILTER" <<< "$RESPONSE" >/dev/null; then
        echo "FAIL - $NAME"
        echo "$RESPONSE"
        exit 1
    fi

    PASS=$((PASS + 1))
    echo "PASS - $NAME"
}

api() {
    /usr/bin/php -d auto_prepend_file= "$TEST/api.php" "$@" 2>/dev/null
}

# Special characters that a shell or a sloppy parser would change.
# shellcheck disable=SC2016
SECRET='p"a$(id)`\ ß'\'' #x '
printf '%s' "$SECRET" > "$TEST/password"

settings() {
    jq -nc --arg url "$URL" --arg password "$1" --arg pin "$2" \
        '{url: $url, user: "admin", password: $password, pinned_key: $pin}'
}

start_server first 0
PORT=$(cat "$TEST/port")
URL="https://127.0.0.1:$PORT"

check "Nothing configured" "$(api get)" \
    '.ok and .url == "" and .has_password == false and .invalid == false'

check "Missing password rejected" "$(api test "$(settings '' '')")" \
    '.http_code == 400 and .error == "Enter the KVM password"'

check "HTTP URL rejected" \
    "$(api test '{"url":"http://127.0.0.1","user":"a","password":"b"}')" \
    '.http_code == 400'

check "Line break in password rejected" \
    "$(api save "$(settings $'a\nKVM_URL=https://x' '')")" \
    '.http_code == 400'

check "Malformed pin rejected" \
    "$(api test "$(settings x 'sha256//x')")" '.http_code == 400'

RESPONSE=$(api test "$(settings "$SECRET" '')")
check "Self-signed certificate reported" "$RESPONSE" \
    '.connected == false and .certificate_changed == false and
     .certificate.name == "first-kvm"'

FINGERPRINT=$(openssl x509 -in "$TEST/first.crt" -noout -fingerprint -sha256)
check "Fingerprint matches the certificate" "$RESPONSE" \
    ".certificate.fingerprint == \"${FINGERPRINT#*=}\""

[[ ! -e "$TEST/requests" ]]
echo "PASS - Nothing sent to an untrusted KVM"

PIN=$(jq -r '.certificate.pinned_key' <<< "$RESPONSE")

check "Accepted certificate connects" \
    "$(api test "$(settings "$SECRET" "$PIN")")" \
    '.connected and .ports[0].id == "1.1" and .ports[0].index == 0'

grep -qx '/api/auth/logout' "$TEST/requests"
[[ -z "$(find "$TEST/runtime" -name '.kvm-*')" ]]
[[ ! -e "$TEST/config/secrets" ]]
echo "PASS - Test logs out and leaves nothing behind"

check "Wrong password reported" "$(api test "$(settings wrong "$PIN")")" \
    '.connected == false and (.message | startswith("Login failed"))'

touch "$TEST/no-ports"
check "KVM without ports reported" \
    "$(api test "$(settings "$SECRET" "$PIN")")" \
    '.connected == false and (.message | contains("not supported"))'
rm "$TEST/no-ports"

touch "$TEST/runtime/kvm-session.old" "$TEST/config/state/server-start.pending"
check "Pending operation blocks saving" \
    "$(api save "$(settings "$SECRET" "$PIN")")" '.http_code == 409'
rm "$TEST/config/state/server-start.pending"

check "Settings saved" "$(api save "$(settings "$SECRET" "$PIN")")" '.saved'
[[ "$(stat -c %a "$TEST/config/secrets/credentials.conf")" == 600 ]]
[[ ! -e "$TEST/runtime/kvm-session.old" ]]
echo "PASS - File protected and cached session dropped"

RESPONSE=$(api get)
check "Saved settings returned without password" "$RESPONSE" \
    ".has_password and .pinned_key == \"$PIN\" and (has(\"password\") | not)"

check "Stored password reused" "$(api test "$(settings '' "$PIN")")" '.connected'

OTHER=$(settings '' "$PIN" | jq -c '.url = "https://192.0.2.1"')
check "Stored password not sent to another URL" "$(api test "$OTHER")" \
    '.http_code == 400'

# The workers use the saved file, password and pin included.
STATUS=$(sed "s|mountpoint -q /boot|mountpoint -q /|" \
    "$TEST/scripts/kvm-status.sh" > "$TEST/scripts/status-test.sh"
    bash "$TEST/scripts/status-test.sh" 2>/dev/null)
check "Status script connects with the saved file" "$STATUS" \
    '.ok and .active_id == "1.1"'

stop_server
: > "$TEST/requests"
start_server second "$PORT"

check "Changed certificate reported" "$(api test "$(settings '' "$PIN")")" \
    '.connected == false and .certificate_changed and
     .certificate.name == "second-kvm"'

if bash "$TEST/scripts/status-test.sh" >/dev/null 2>&1; then
    echo "FAIL - Status script accepted a changed certificate"
    exit 1
fi

[[ ! -s "$TEST/requests" ]]
echo "PASS - Nothing sent to a KVM with another key"

stop_server
check "Unreachable KVM reported" "$(api test "$(settings '' "$PIN")")" \
    '.connected == false and (.message | startswith("KVM not reachable"))'

# Files written by hand before this version have no pin.
printf 'KVM_URL=%s/\nKVM_USER=admin\nKVM_PASSWORD="x"\n' "$URL" \
    > "$TEST/config/secrets/credentials.conf"
check "Existing file without pin" "$(api get)" \
    ".has_password and .pinned_key == \"\" and .url == \"$URL\""

echo 'KVM_PINNED_KEY=/etc/passwd' >> "$TEST/config/secrets/credentials.conf"
check "Invalid pin in file reported" "$(api get)" '.invalid'

echo
echo "SUCCESS - KVM settings tests passed ($PASS checks)"

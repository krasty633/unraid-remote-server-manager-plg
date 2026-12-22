<?php

declare(strict_types=1);

require_once __DIR__ . '/jobs.php';
require_once __DIR__ . '/server-config-api.php';
require_once __DIR__ . '/shutdown-profile.php';

const RSM_SHUTDOWN_KEY =
    '/boot/config/plugins/remote.server.manager/secrets/shutdown_key';
const RSM_SHUTDOWN_HOSTS =
    '/boot/config/plugins/remote.server.manager/secrets/shutdown_known_hosts';

/**
 * The authorized_keys entry for the target. "restrict" turns off
 * terminals and forwarding, the forced command allows a login test and
 * the shutdown. $publicKey must be a validated ed25519 key.
 */
function shutdownAuthorizedKey(string $publicKey): string
{
    return 'restrict,command="case \"$SSH_ORIGINAL_COMMAND\" in ' .
        'check) [ -x /sbin/shutdown ] && echo rsm-ready;; ' .
        'shutdown) /sbin/shutdown -h now >/dev/null 2>&1 && ' .
        'echo rsm-accepted;; *) exit 64;; esac" ' .
        $publicKey . ' remote-server-manager-shutdown';
}

/**
 * The command the user runs once on the target. It replaces only the
 * entry of this key, and shows the host key for comparison. Unraid
 * links /root/.ssh to the flash drive; warn if that is not the case.
 */
function shutdownInstallCommand(string $publicKey): string
{
    $key = explode(' ', $publicKey)[1];

    return implode("\n", [
        '(',
        'umask 077',
        'F=/root/.ssh/authorized_keys',
        'mkdir -p /root/.ssh && touch "$F" || exit 1',
        '[ -z "$(tail -c 1 "$F")" ] || echo >> "$F"',
        "sed -i '\\|" . $key . "|d' \"\$F\"",
        "printf '%s\\n' '" . shutdownAuthorizedKey($publicKey) .
            "' >> \"\$F\" && echo \"Key installed\"",
        'if [ -e /etc/unraid-version ]; then',
        '    case "$(readlink -f /root/.ssh)" in',
        '        /boot/*) echo "OK: stored on the boot device" ;;',
        '        *) echo "WARNING: the key will be lost on reboot" ;;',
        '    esac',
        'fi',
        'ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub',
        ')'
    ]);
}

/**
 * Run the setup helper. Returns [exit code, output].
 */
function runShutdownSetup(string ...$arguments): array
{
    $output = [];
    $exitCode = 0;

    exec(
        '/usr/bin/timeout -k 5s 45s /bin/bash ' .
        implode(' ', array_map('escapeshellarg', [
            __DIR__ . '/../scripts/shutdown-setup.sh',
            ...$arguments
        ])) . ' 2>/dev/null',
        $output,
        $exitCode
    );

    return [$exitCode, trim(implode("\n", $output))];
}

function isEd25519Key(string $key): bool
{
    return preg_match('#^ssh-ed25519 [A-Za-z0-9+/]{68}$#D', $key) === 1;
}

/** Fingerprint in the format of ssh-keygen. */
function sshFingerprint(string $key): string
{
    return 'SHA256:' . rtrim(base64_encode(hash(
        'sha256',
        (string) base64_decode(explode(' ', $key)[1]),
        true
    )), '=');
}

/**
 * Confirmed host keys by server ID.
 */
function readShutdownHosts(string $path = RSM_SHUTDOWN_HOSTS): array
{
    $hosts = [];

    if (!is_file($path) || is_link($path)) {
        return $hosts;
    }

    foreach (@file($path, FILE_IGNORE_NEW_LINES) ?: [] as $line) {
        [$id, $key] = explode(' ', $line, 2) + [1 => ''];

        if (isEd25519Key($key)) {
            $hosts[$id] = $key;
        }
    }

    return $hosts;
}

function saveShutdownHost(
    string $id,
    string $key,
    string $path = RSM_SHUTDOWN_HOSTS
): void {
    $hosts = readShutdownHosts($path);
    $hosts[$id] = $key;
    $content = '';

    foreach ($hosts as $host => $hostKey) {
        $content .= $host . ' ' . $hostKey . "\n";
    }

    writeRegistryFile($path, $content);
}

/**
 * Network shares of the target that are mounted on this host. Reads
 * only the mount table, so an unresponsive share cannot block it.
 */
function mountsFromServer(string $ip, string $mountTable): array
{
    $mounts = [];

    foreach (explode("\n", $mountTable) as $line) {
        $fields = explode(' ', $line);

        if (count($fields) < 4 ||
            !in_array($fields[2], ['cifs', 'smb3', 'nfs', 'nfs4'], true)) {
            continue;
        }

        if (in_array('addr=' . $ip, explode(',', $fields[3]), true) ||
            str_starts_with($fields[0], '//' . $ip . '/') ||
            str_starts_with($fields[0], $ip . ':')) {
            $mounts[] = stripcslashes($fields[1]);
        }
    }

    return array_values(array_unique($mounts));
}

function shutdownProfileFromRequest(): array
{
    $id = $_POST['server_id'] ?? null;

    if (!is_string($id) ||
        !preg_match('/^[a-z0-9][a-z0-9_-]{0,63}$/D', $id)) {
        throw new InvalidArgumentException('Invalid server ID');
    }

    try {
        return buildShutdownProfile(
            loadServerRegistry(),
            $id,
            getLocalIPv4Addresses()
        );
    } catch (RuntimeException $e) {
        throw new RegistryBlocked($e->getMessage());
    }
}

function testShutdownAccess(array $profile, string $accepted): array
{
    $id = $profile['id'];
    $address = [$profile['management_ip'], (string) $profile['ssh_port']];

    [, $key] = runShutdownSetup('scan', ...$address);

    if (!isEd25519Key($key)) {
        return [
            'ok' => true,
            'state' => 'failed',
            'message' => 'No SSH server with an ed25519 host key answers. ' .
                'Check that SSH is enabled and the SSH port.'
        ];
    }

    $known = readShutdownHosts()[$id] ?? null;

    if ($known !== $key) {
        $fingerprint = sshFingerprint($key);

        if (!hash_equals($fingerprint, $accepted)) {
            return [
                'ok' => true,
                'state' => 'confirm',
                'fingerprint' => $fingerprint,
                'changed' => $known !== null
            ];
        }

        saveShutdownHost($id, $key);
    }

    [$exitCode] = runShutdownSetup('check', $id, ...$address);

    return $exitCode === 0
        ? ['ok' => true, 'state' => 'ready']
        : [
            'ok' => true,
            'state' => 'failed',
            'message' => 'The server does not accept the shutdown key. ' .
                'Run the command above on it, then test again.'
        ];
}

function shutdownRespond(callable $callback): never
{
    try {
        $response = $callback();

    } catch (InvalidArgumentException $e) {
        respond(['ok' => false, 'error' => $e->getMessage()], 400);

    } catch (RegistryBlocked $e) {
        respond(['ok' => false, 'error' => $e->getMessage()], 409);

    } catch (Throwable $e) {
        error_log('Remote Server Manager: ' . $e->getMessage());
        respond(['ok' => false, 'error' => 'Remote shutdown unavailable'], 503);
    }

    respond($response);
}

/**
 * What the user should know before confirming a shutdown.
 */
function shutdownPrecheck(): never
{
    shutdownRespond(function (): array {
        $profile = shutdownProfileFromRequest();

        return [
            'ok' => true,
            'ready' => is_file(RSM_SHUTDOWN_KEY) &&
                isset(readShutdownHosts()[$profile['id']]),
            'mounts' => mountsFromServer(
                $profile['management_ip'],
                (string) @file_get_contents('/proc/self/mounts')
            )
        ];
    });
}

function shutdownSetupGet(): never
{
    shutdownRespond(fn() => withRegistryLocks(function (): array {
        [$exitCode, $key] = runShutdownSetup('key');

        if ($exitCode !== 0 || !isEd25519Key($key)) {
            throw new RuntimeException('Shutdown key unavailable');
        }

        return ['ok' => true, 'command' => shutdownInstallCommand($key)];
    }, true));
}

function shutdownSetupTest(): never
{
    shutdownRespond(function (): array {
        $accepted = $_POST['fingerprint'] ?? '';

        if (!is_string($accepted)) {
            throw new InvalidArgumentException('Invalid fingerprint');
        }

        return withRegistryLocks(
            fn() => testShutdownAccess(
                shutdownProfileFromRequest(),
                $accepted
            ),
            true
        );
    });
}

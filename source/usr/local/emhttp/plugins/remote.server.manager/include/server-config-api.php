<?php

declare(strict_types=1);

require_once __DIR__ . '/server-api.php';
require_once __DIR__ . '/jobs.php';
require_once __DIR__ . '/local-network.php';

const RSM_BOOT_MOUNT = '/boot';

const RSM_MANAGEMENT_LOCK = RSM_RUNTIME . '/management.lock';

class RegistryConflict extends RuntimeException {}
class RegistryBlocked extends RuntimeException {}

function readRegistryConfiguration(
    string $path = RSM_SERVER_CONFIG
): array {
    $missing = isServerRegistryMissing($path);

    if (!$missing &&
        (!is_file($path) || is_link($path) || !is_readable($path))) {
        throw new RuntimeException('Registry unavailable');
    }

    $content = $missing
        ? RSM_EMPTY_REGISTRY
        : file_get_contents($path);

    if ($content === false) {
        throw new RuntimeException('Unable to read registry');
    }

    $config = json_decode(
        $content,
        true,
        512,
        JSON_THROW_ON_ERROR
    );

    $registry = validateServerRegistry($config);
    $response = buildServerList($registry);

    return [
        'missing' => $missing,
        'content' => $content,
        'revision' => hash('sha256', $content),
        'config' => [
            'schema_version' => 1,
            'servers' => $response['servers']
        ]
    ];
}

function writeRegistryFile(
    string $path,
    string $content
): void {
    $directory = dirname($path);

    if (!is_dir($directory) || !is_writable($directory)) {
        throw new RuntimeException('Registry directory unavailable');
    }

    $temporary = tempnam($directory, '.registry-');

    if ($temporary === false) {
        throw new RuntimeException('Unable to create temporary file');
    }

    try {
        if (dirname($temporary) !== $directory) {
            throw new RuntimeException('Invalid temporary file location');
        }

        if (!chmod($temporary, 0600)) {
            throw new RuntimeException('Unable to set file permissions');
        }

        $handle = fopen($temporary, 'wb');

        if ($handle === false) {
            throw new RuntimeException('Unable to open temporary file');
        }

        try {
            if (fwrite($handle, $content) !== strlen($content) ||
                !fflush($handle) ||
                !fsync($handle)) {
                throw new RuntimeException('Unable to write registry');
            }
        } finally {
            fclose($handle);
        }

        if (!rename($temporary, $path)) {
            throw new RuntimeException('Unable to replace registry');
        }
    } finally {
        if (is_file($temporary)) {
            unlink($temporary);
        }
    }
}

function validateRegistryTransition(
    array $current,
    array $proposed,
    array $localIps
): void {
    $localHost = null;

    foreach ($current['servers'] as $server) {
        if ($server['local_host']) {
            $localHost = $server;
            break;
        }
    }

    $protectedHostFound = false;

    foreach ($proposed['servers'] as $server) {
        if ($server['power_management'] &&
            in_array(
                $server['management_ip'],
                $localIps,
                true
            )) {
            throw new RegistryBlocked(
                'Power management cannot target a local IP address'
            );
        }

        if ($server['remote_shutdown']['enabled'] &&
            in_array(
                $server['management_ip'],
                $localIps,
                true
            )) {
            throw new RegistryBlocked(
                'Remote shutdown cannot target a local IP address'
            );
        }

        if ($server['local_host'] &&
            !in_array(
                $server['management_ip'],
                $localIps,
                true
            )) {
            throw new RegistryBlocked(
                'Local Host must use a local IP address'
            );
        }

        if ($localHost !== null &&
            $server['id'] === $localHost['id']) {
            if (!$server['local_host'] ||
                $server['power_management'] ||
                $server['kvm'] !== $localHost['kvm']) {
                throw new RegistryBlocked(
                    'Local Host configuration is protected'
                );
            }

            $protectedHostFound = true;
        }
    }

    if ($localHost !== null && !$protectedHostFound) {
        throw new RegistryBlocked(
            'Local Host cannot be removed'
        );
    }
}

function requireBootStorage(): void
{
    $output = [];
    $exitCode = 0;

    exec(
        'mountpoint -q -- ' .
        escapeshellarg(RSM_BOOT_MOUNT),
        $output,
        $exitCode
    );

    if ($exitCode !== 0) {
        throw new RegistryBlocked(
            'Boot storage unavailable'
        );
    }
}

function saveRegistryConfiguration(
    array $config,
    string $revision,
    string $path = RSM_SERVER_CONFIG
): array {
    $registry = validateServerRegistry($config);
    $response = buildServerList($registry);

    $normalized = [
        'schema_version' => 1,
        'servers' => $response['servers']
    ];

    $current = readRegistryConfiguration($path);

    if (!hash_equals($current['revision'], $revision)) {
        throw new RegistryConflict(
            'Registry changed. Reload configuration before saving.'
        );
    }

    validateRegistryTransition(
        $current['config'],
        $normalized,
        getLocalIPv4Addresses()
    );

    if ($current['config'] === $normalized) {
        return [
            'ok' => true,
            'changed' => false,
            'revision' => $current['revision'],
            'config' => $normalized
        ];
    }

    $content = json_encode(
        $normalized,
        JSON_PRETTY_PRINT |
        JSON_UNESCAPED_SLASHES |
        JSON_UNESCAPED_UNICODE |
        JSON_THROW_ON_ERROR
    ) . "\n";

    if (!$current['missing']) {
        writeRegistryFile(
            $path . '.bak',
            $current['content']
        );
    }

    writeRegistryFile($path, $content);

    return [
        'ok' => true,
        'changed' => true,
        'revision' => hash('sha256', $content),
        'config' => $normalized
    ];
}

/**
 * Run a callback while holding the worker and KVM management locks,
 * so that no power or KVM operation runs at the same time.
 * With $allowPending false, an unresolved power operation blocks.
 */
function withRegistryLocks(
    callable $callback,
    bool $allowPending = false
): array {
    ensureRuntime();

    $worker = fopen(RSM_RUNTIME . '/worker.lock', 'c');

    if ($worker === false) {
        throw new RuntimeException('Worker lock unavailable');
    }

    try {
        if (!acquireLock($worker, lockWait('RSM_LOCK_WAIT', 3))) {
            throw new RegistryBlocked('Operation in progress');
        }

        $management = fopen(RSM_MANAGEMENT_LOCK, 'c');

        if ($management === false) {
            throw new RuntimeException('Management lock unavailable');
        }

        try {
            if (!acquireLock($management, lockWait('RSM_KVM_LOCK_WAIT', 15))) {
                throw new RegistryBlocked('KVM operation in progress');
            }

            if (!$allowPending && hasPendingPowerOperation()) {
                throw new RegistryBlocked(
                    'Unresolved power operation or storage unavailable'
                );
            }

            requireBootStorage();

            return $callback();

        } finally {
            fclose($management);
        }

    } finally {
        fclose($worker);
    }
}

function serverConfigGet(): never
{
    try {
        $current = readRegistryConfiguration();

        $response = [
            'ok' => true,
            'revision' => $current['revision'],
            'config' => $current['config']
        ];

    } catch (Throwable $e) {
        error_log(
            'Remote Server Manager: ' . $e->getMessage()
        );

        respond([
            'ok' => false,
            'error' => 'Registry unavailable or invalid'
        ], 503);
    }

    respond($response);
}

function serverConfigSave(): never
{
    $revision = $_POST['revision'] ?? null;
    $payload = $_POST['config'] ?? null;

    if (!is_string($revision) ||
        !preg_match('/^[a-f0-9]{64}$/D', $revision) ||
        !is_string($payload) ||
        strlen($payload) > 1048576) {
        respond([
            'ok' => false,
            'error' => 'Invalid configuration request'
        ], 400);
    }

    try {
        $config = json_decode(
            $payload,
            true,
            512,
            JSON_THROW_ON_ERROR
        );

        if (!is_array($config)) {
            throw new RuntimeException('Invalid configuration');
        }

        validateServerRegistry($config);

    } catch (Throwable $e) {
        respond([
            'ok' => false,
            'error' => $e->getMessage()
        ], 400);
    }

    try {
        $response = withRegistryLocks(
            fn() => saveRegistryConfiguration($config, $revision)
        );

    } catch (RegistryConflict | RegistryBlocked $e) {
        respond([
            'ok' => false,
            'error' => $e->getMessage()
        ], 409);

    } catch (Throwable $e) {
        error_log(
            'Remote Server Manager: ' . $e->getMessage()
        );

        respond([
            'ok' => false,
            'error' => 'Unable to save server configuration'
        ], 503);
    }

    respond($response);
}

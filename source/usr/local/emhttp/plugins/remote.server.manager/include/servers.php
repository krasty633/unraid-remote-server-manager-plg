<?php

declare(strict_types=1);

const RSM_SERVER_CONFIG =
    '/boot/config/plugins/remote.server.manager/servers.json';

function validateServerRegistry(array $config): array
{
    if (($config['schema_version'] ?? null) !== 1) {
        throw new RuntimeException('Unsupported schema version');
    }

    $servers = $config['servers'] ?? null;

    if (!is_array($servers) || !array_is_list($servers)) {
        throw new RuntimeException('Invalid server list');
    }

    $registry = [];
    $usedPorts = [];
    $usedPortIds = [];
    $usedIps = [];
    $localHosts = 0;

    foreach ($servers as $server) {
        if (!is_array($server)) {
            throw new RuntimeException('Invalid server profile');
        }

        $id = $server['id'] ?? null;

        if (!is_string($id) ||
            !preg_match('/^[a-z0-9][a-z0-9_-]{0,63}$/D', $id)) {
            throw new RuntimeException('Invalid server ID');
        }

        if (isset($registry[$id])) {
            throw new RuntimeException("Duplicate server ID: $id");
        }

        $name = $server['name'] ?? null;

        if (!is_string($name) ||
            trim($name) === '' ||
            strlen($name) > 128 ||
            preg_match('/[\x00-\x1F\x7F]/', $name)) {
            throw new RuntimeException("Invalid server name: $id");
        }

        $ip = $server['management_ip'] ?? null;

        if (!is_string($ip) ||
            !filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4)) {
            throw new RuntimeException("Invalid management IP: $id");
        }

        if (isset($usedIps[$ip])) {
            throw new RuntimeException("Duplicate management IP: $ip");
        }

        $url = $server['webgui_url'] ?? null;

        if (!is_string($url) ||
            !filter_var($url, FILTER_VALIDATE_URL)) {
            throw new RuntimeException("Invalid WebGUI URL: $id");
        }

        $parts = parse_url($url);

        if ($parts === false ||
            !in_array($parts['scheme'] ?? '', ['http', 'https'], true) ||
            empty($parts['host']) ||
            isset($parts['user']) ||
            isset($parts['pass'])) {
            throw new RuntimeException("Unsafe WebGUI URL: $id");
        }

        if (!in_array(
            $server['os'] ?? null,
            ['unraid', 'linux'],
            true
        )) {
            throw new RuntimeException("Unsupported server OS: $id");
        }

        foreach (['enabled', 'local_host', 'power_management'] as $key) {
            if (!is_bool($server[$key] ?? null)) {
                throw new RuntimeException("Invalid $key flag: $id");
            }
        }

        if ($server['local_host']) {
            $localHosts++;

            if ($localHosts > 1) {
                throw new RuntimeException('Multiple local hosts');
            }

            if ($server['power_management']) {
                throw new RuntimeException(
                    "Local host power management prohibited: $id"
                );
            }
        }

        $shutdown = $server['remote_shutdown'] ?? null;

        // Missing in configurations saved before remote shutdown.
        if (array_key_exists('remote_shutdown', $server)) {
            $sshPort = $shutdown['ssh_port'] ?? null;

            if (!is_array($shutdown) ||
                !is_bool($shutdown['enabled'] ?? null) ||
                !is_int($sshPort) || $sshPort < 1 || $sshPort > 65535) {
                throw new RuntimeException(
                    "Invalid remote shutdown settings: $id"
                );
            }

            if ($shutdown['enabled'] && $server['local_host']) {
                throw new RuntimeException(
                    "Local host remote shutdown prohibited: $id"
                );
            }
        }

        $kvm = $server['kvm'] ?? null;

        if (!is_array($kvm) ||
            ($kvm['provider'] ?? null) !== 'glinet-kvm') {
            throw new RuntimeException("Unsupported KVM provider: $id");
        }

        $port = $kvm['port'] ?? null;
        $portId = $kvm['port_id'] ?? null;

        if (!is_int($port) || $port < 0 || $port > 255) {
            throw new RuntimeException("Invalid KVM port: $id");
        }

        if (!is_string($portId) ||
            !preg_match('/^[1-9][0-9]*\.[1-9][0-9]*$/D', $portId)) {
            throw new RuntimeException("Invalid KVM port ID: $id");
        }

        if (isset($usedPorts[$port]) ||
            isset($usedPortIds[$portId])) {
            throw new RuntimeException("Duplicate KVM assignment: $id");
        }

        $timeouts = $server['timeouts'] ?? null;

        if (!is_array($timeouts)) {
            throw new RuntimeException("Missing timeouts: $id");
        }

        foreach (['boot', 'shutdown'] as $key) {
            $value = $timeouts[$key] ?? null;

            if (!is_int($value) || $value < 30 || $value > 3600) {
                throw new RuntimeException("Invalid $key timeout: $id");
            }
        }

        $interval = $timeouts['poll_interval'] ?? null;

        if (!is_int($interval) || $interval < 1 || $interval > 30) {
            throw new RuntimeException("Invalid polling interval: $id");
        }

        $usedIps[$ip] = true;
        $usedPorts[$port] = true;
        $usedPortIds[$portId] = true;

        $registry[$id] = $server;
    }

    return $registry;
}

// Stands in for a registry that has not been created yet.
const RSM_EMPTY_REGISTRY = '{"schema_version":1,"servers":[]}';

/**
 * True on a new installation: the configuration directory is there,
 * but no registry has been saved. An unavailable flash drive also
 * lacks the directory and is therefore not mistaken for a new setup.
 */
function isServerRegistryMissing(string $path): bool
{
    clearstatcache(true, $path);

    return is_dir(dirname($path)) &&
        is_readable(dirname($path)) &&
        !file_exists($path) &&
        !is_link($path);
}

/**
 * Status and overview requests set $allowMissing and get an empty
 * registry on a new installation. Power and KVM operations stay strict.
 */
function loadServerRegistrySnapshot(
    string $path = RSM_SERVER_CONFIG,
    bool $allowMissing = false
): array {
    if ($allowMissing && isServerRegistryMissing($path)) {
        return [
            'registry' => [],
            'revision' => hash('sha256', RSM_EMPTY_REGISTRY)
        ];
    }

    if (!is_file($path) || !is_readable($path)) {
        throw new RuntimeException('Server configuration unavailable');
    }

    $content = file_get_contents($path);

    if ($content === false) {
        throw new RuntimeException('Unable to read server configuration');
    }

    $config = json_decode(
        $content,
        true,
        512,
        JSON_THROW_ON_ERROR
    );

    if (!is_array($config)) {
        throw new RuntimeException('Invalid server configuration');
    }

    return [
        'registry' => validateServerRegistry($config),
        'revision' => hash('sha256', $content)
    ];
}

function loadServerRegistry(
    string $path = RSM_SERVER_CONFIG,
    bool $allowMissing = false
): array {
    return loadServerRegistrySnapshot($path, $allowMissing)['registry'];
}

/**
 * Remote shutdown is off unless it was enabled for the server.
 */
function remoteShutdownSettings(array $server): array
{
    return [
        'enabled' => $server['remote_shutdown']['enabled'] ?? false,
        'ssh_port' => $server['remote_shutdown']['ssh_port'] ?? 22
    ];
}

function getServerProfile(array $registry, string $id): array
{
    if (!isset($registry[$id])) {
        throw new RuntimeException('Unknown server ID');
    }

    return $registry[$id];
}

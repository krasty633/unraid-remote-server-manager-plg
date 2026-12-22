<?php

declare(strict_types=1);

/**
 * Connection data of a server that may be shut down. The Unraid host
 * itself is refused by its flag and by its IP addresses.
 */
function buildShutdownProfile(
    array $registry,
    string $id,
    array $localIps
): array {
    $server = getServerProfile($registry, $id);

    if (!$server['enabled']) {
        throw new RuntimeException('Server disabled');
    }

    if ($server['local_host'] ||
        in_array($server['management_ip'], $localIps, true)) {
        throw new RuntimeException('Local host protected');
    }

    $settings = remoteShutdownSettings($server);

    if (!$settings['enabled']) {
        throw new RuntimeException('Remote shutdown disabled');
    }

    return [
        'id' => $server['id'],
        'management_ip' => $server['management_ip'],
        'ssh_port' => $settings['ssh_port'],
        'shutdown_timeout' => $server['timeouts']['shutdown'],
        'poll_interval' => $server['timeouts']['poll_interval']
    ];
}

<?php

declare(strict_types=1);

require_once __DIR__ . '/servers.php';

function getNetworkStatus(string $ip): string
{
    if (!filter_var($ip, FILTER_VALIDATE_IP, FILTER_FLAG_IPV4)) {
        return 'UNKNOWN';
    }

    if (!is_executable('/bin/ping')) {
        return 'UNKNOWN';
    }

    $output = [];
    $exitCode = 0;

    exec(
        '/bin/ping -n -c 1 -W 1 -w 2 ' .
        escapeshellarg($ip) .
        ' 2>&1',
        $output,
        $exitCode
    );

    return match ($exitCode) {
        0 => 'ONLINE',
        1 => 'UNREACHABLE',
        default => 'UNKNOWN'
    };
}

function buildNetworkStatus(array $registry): array
{
    $servers = [];

    foreach ($registry as $server) {
        $servers[] = [
            'id' => $server['id'],
            'network' => $server['enabled']
                ? getNetworkStatus($server['management_ip'])
                : 'DISABLED',
            'observed_at' => time()
        ];
    }

    return [
        'ok' => true,
        'servers' => $servers
    ];
}

function serverNetworkStatus(): never
{
    try {
        $registry = loadServerRegistry(allowMissing: true);
        $response = buildNetworkStatus($registry);
    } catch (Throwable $e) {
        error_log(
            'Remote Server Manager: ' . $e->getMessage()
        );

        respond([
            'ok' => false,
            'error' => 'Network status unavailable'
        ], 503);
    }

    respond($response);
}

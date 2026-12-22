<?php

declare(strict_types=1);

require_once __DIR__ . '/servers.php';

function buildServerList(array $registry): array
{
    $servers = [];

    foreach ($registry as $server) {
        $servers[] = [
            'id' => $server['id'],
            'name' => $server['name'],
            'management_ip' => $server['management_ip'],
            'webgui_url' => $server['webgui_url'],
            'os' => $server['os'],
            'enabled' => $server['enabled'],
            'local_host' => $server['local_host'],
            'power_management' => $server['power_management'],
            'remote_shutdown' => remoteShutdownSettings($server),
            'kvm' => [
                'provider' => $server['kvm']['provider'],
                'port' => $server['kvm']['port'],
                'port_id' => $server['kvm']['port_id']
            ],
            'timeouts' => [
                'boot' => $server['timeouts']['boot'],
                'shutdown' => $server['timeouts']['shutdown'],
                'poll_interval' => $server['timeouts']['poll_interval']
            ]
        ];
    }

    return [
        'ok' => true,
        'schema_version' => 1,
        'count' => count($servers),
        'servers' => $servers
    ];
}

function serverList(): never
{
    try {
        $snapshot = loadServerRegistrySnapshot(allowMissing: true);

        $response = buildServerList($snapshot['registry']);
        $response['revision'] = $snapshot['revision'];
    } catch (Throwable $e) {
        error_log(
            'Remote Server Manager: ' . $e->getMessage()
        );

        respond([
            'ok' => false,
            'error' => 'Server registry unavailable or invalid'
        ], 503);
    }

    respond($response);
}

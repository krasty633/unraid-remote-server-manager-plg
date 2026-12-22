<?php

declare(strict_types=1);

require_once __DIR__ . '/servers.php';

function buildKvmStatus(array $registry, array $state): array
{
    if (($state['ok'] ?? null) !== true ||
        ($state['synced'] ?? null) !== true ||
        !is_int($state['active_port'] ?? null) ||
        !is_string($state['active_id'] ?? null) ||
        !is_array($state['ports'] ?? null) ||
        !is_int($state['observed_at'] ?? null)) {
        throw new RuntimeException('Invalid KVM status response');
    }

    $ports = [];
    $portIds = [];

    foreach ($state['ports'] as $port) {
        if (!is_array($port) ||
            !is_int($port['index'] ?? null) ||
            !is_string($port['id'] ?? null) ||
            !is_bool($port['active'] ?? null) ||
            !is_bool($port['video_connected'] ?? null) ||
            !is_bool($port['usb_connected'] ?? null)) {
            throw new RuntimeException('Invalid KVM port data');
        }

        if (isset($ports[$port['index']]) ||
            isset($portIds[$port['id']])) {
            throw new RuntimeException('Duplicate KVM port data');
        }

        $ports[$port['index']] = $port;
        $portIds[$port['id']] = true;
    }

    $active = $ports[$state['active_port']] ?? null;

    if ($active === null ||
        $active['id'] !== $state['active_id'] ||
        $active['active'] !== true) {
        throw new RuntimeException('Inconsistent active KVM port');
    }

    foreach ($ports as $port) {
        if ($port['active'] !==
            ($port['index'] === $state['active_port'])) {
            throw new RuntimeException('Inconsistent KVM selection');
        }
    }

    $atx = $state['atx'] ?? null;

    $atxValid = is_array($atx)
        && is_bool($atx['enabled'] ?? null)
        && is_bool($atx['busy'] ?? null)
        && in_array($atx['power'] ?? null, ['on', 'off'], true);

    $servers = [];

    foreach ($registry as $server) {
        $port = $ports[$server['kvm']['port']] ?? null;

        $matched = $port !== null
            && $port['id'] === $server['kvm']['port_id'];

        $selected = $matched
            && $port['index'] === $state['active_port']
            && $port['id'] === $state['active_id'];

        $power = 'UNKNOWN';

        if (!$server['enabled']) {
            $power = 'DISABLED';
        } elseif (!$matched) {
            $power = 'PORT MISMATCH';
        } elseif (!$selected) {
            $power = 'NOT SELECTED';
        } elseif ($atxValid) {
            if (!$atx['enabled']) {
                $power = 'ATX UNAVAILABLE';
            } elseif ($atx['busy']) {
                $power = 'ATX BUSY';
            } else {
                $power = strtoupper($atx['power']);
            }
        }

        $servers[] = [
            'id' => $server['id'],
            'port_matched' => $matched,
            'selected' => $selected,
            'video_connected' => $matched
                ? $port['video_connected'] : null,
            'usb_connected' => $matched
                ? $port['usb_connected'] : null,
            'power' => $power
        ];
    }

    return [
        'ok' => true,
        'active_port' => $state['active_port'],
        'active_id' => $state['active_id'],
        'observed_at' => $state['observed_at'],
        'servers' => $servers
    ];
}

function serverKvmStatus(): never
{
    $script = __DIR__ . '/../scripts/kvm-status.sh';

    if (!is_readable($script)) {
        respond([
            'ok' => false,
            'error' => 'KVM status provider unavailable'
        ], 503);
    }

    try {
        $registry = loadServerRegistry(allowMissing: true);

        $output = [];
        $exitCode = 0;

        exec(
            '/usr/bin/timeout -k 15s 12s /bin/bash ' . escapeshellarg($script) .
            ' 2>/dev/null',
            $output,
            $exitCode
        );

        if ($exitCode === 75) {
            respond([
                'ok' => false,
                'error' => 'KVM controller busy'
            ], 409);
        }

        if ($exitCode !== 0) {
            throw new RuntimeException('KVM status request failed');
        }

        $state = json_decode(
            implode("\n", $output),
            true,
            512,
            JSON_THROW_ON_ERROR
        );

        $response = buildKvmStatus($registry, $state);

    } catch (Throwable $e) {
        error_log(
            'Remote Server Manager: ' . $e->getMessage()
        );

        respond([
            'ok' => false,
            'error' => 'KVM status unavailable'
        ], 503);
    }

    respond($response);
}

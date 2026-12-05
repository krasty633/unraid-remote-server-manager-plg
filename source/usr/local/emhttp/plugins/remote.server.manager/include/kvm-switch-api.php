<?php

declare(strict_types=1);

require_once __DIR__ . '/servers.php';

function serverKvmSwitch(): never
{
    $id = $_POST['server_id'] ?? null;

    if (!is_string($id) ||
        !preg_match('/^[a-z0-9][a-z0-9_-]{0,63}$/D', $id)) {
        respond([
            'ok' => false,
            'error' => 'Invalid server ID'
        ], 400);
    }

    try {
        $registry = loadServerRegistry();
    } catch (Throwable $e) {
        respond([
            'ok' => false,
            'error' => 'Server registry unavailable'
        ], 503);
    }

    if (!isset($registry[$id])) {
        respond([
            'ok' => false,
            'error' => 'Unknown server ID'
        ], 404);
    }

    $server = getServerProfile($registry, $id);

    if (!$server['enabled']) {
        respond([
            'ok' => false,
            'error' => 'Server profile disabled'
        ], 403);
    }

    $script = __DIR__ . '/../scripts/kvm-switch.sh';

    if (!is_readable($script) ||
        !is_executable('/usr/bin/timeout')) {
        respond([
            'ok' => false,
            'error' => 'KVM switching provider unavailable'
        ], 503);
    }

    $port = $server['kvm']['port'];
    $portId = $server['kvm']['port_id'];

    $output = [];
    $exitCode = 0;

    exec(
        '/usr/bin/timeout -k 15s 45s /bin/bash ' .
        escapeshellarg($script) . ' ' .
        escapeshellarg((string) $port) . ' ' .
        escapeshellarg($portId) .
        ' 2>/dev/null',
        $output,
        $exitCode
    );

    $errors = [
        75 => [409, 'KVM controller or worker busy'],
        76 => [409, 'Pending power operation detected'],
        77 => [403, 'Disable power management before switching'],
        124 => [504, 'KVM switching timeout - verify active port'],
        137 => [504, 'KVM switching interrupted - verify active port']
    ];

    if (isset($errors[$exitCode])) {
        [$httpCode, $message] = $errors[$exitCode];

        respond([
            'ok' => false,
            'error' => $message
        ], $httpCode);
    }

    if ($exitCode !== 0) {
        respond([
            'ok' => false,
            'error' => 'KVM switching failed - verify active port'
        ], 503);
    }

    try {
        $state = json_decode(
            implode("\n", $output),
            true,
            512,
            JSON_THROW_ON_ERROR
        );

        if (!is_array($state) ||
            ($state['ok'] ?? null) !== true ||
            ($state['synced'] ?? null) !== true ||
            ($state['active_port'] ?? null) !== $port ||
            ($state['active_id'] ?? null) !== $portId ||
            !is_int($state['observed_at'] ?? null)) {
            throw new RuntimeException(
                'Invalid switching response'
            );
        }

    } catch (Throwable $e) {
        respond([
            'ok' => false,
            'error' => 'KVM selection could not be verified'
        ], 502);
    }

    $url = $state['kvm_url'] ?? null;

    if (!is_string($url) ||
        !filter_var($url, FILTER_VALIDATE_URL)) {
        respond([
            'ok' => false,
            'error' => 'Invalid KVM WebGUI URL'
        ], 502);
    }

    $parts = parse_url($url);

    if ($parts === false ||
        ($parts['scheme'] ?? '') !== 'https' ||
        empty($parts['host']) ||
        isset($parts['user']) ||
        isset($parts['pass'])) {
        respond([
            'ok' => false,
            'error' => 'Unsafe KVM WebGUI URL'
        ], 502);
    }

    respond([
        'ok' => true,
        'kvm_url' => $url,
        'server_id' => $id,
        'active_port' => $port,
        'active_id' => $portId,
        'synced' => true,
        'observed_at' => $state['observed_at']
    ]);
}

<?php

declare(strict_types=1);

require_once __DIR__ . '/../include/servers.php';

function buildStartProfile(
    array $registry,
    string $id,
    array $localIps
): array {
    $server = getServerProfile($registry, $id);

    if (!$server['enabled']) {
        throw new RuntimeException('Server disabled');
    }

    if ($server['local_host']) {
        throw new RuntimeException('Local host protected');
    }

    if (!$server['power_management']) {
        throw new RuntimeException('Power management disabled');
    }

    if (in_array(
        $server['management_ip'],
        $localIps,
        true
    )) {
        throw new RuntimeException('Local IP address protected');
    }

    return [
        'id' => $server['id'],
        'management_ip' => $server['management_ip'],
        'port' => $server['kvm']['port'],
        'port_id' => $server['kvm']['port_id'],
        'boot_timeout' => $server['timeouts']['boot'],
        'poll_interval' => $server['timeouts']['poll_interval']
    ];
}

function getLocalIPv4Addresses(): array
{
    $output = [];
    $exitCode = 0;

    exec('ip -j -4 addr show 2>/dev/null', $output, $exitCode);

    if ($exitCode !== 0) {
        throw new RuntimeException('Local IP detection failed');
    }

    $interfaces = json_decode(
        implode("\n", $output),
        true,
        512,
        JSON_THROW_ON_ERROR
    );

    if (!is_array($interfaces) || !array_is_list($interfaces)) {
        throw new RuntimeException('Invalid interface response');
    }

    $addresses = [];

    foreach ($interfaces as $interface) {
        foreach ($interface['addr_info'] ?? [] as $address) {
            $ip = $address['local'] ?? null;

            if (is_string($ip) &&
                filter_var(
                    $ip,
                    FILTER_VALIDATE_IP,
                    FILTER_FLAG_IPV4
                )) {
                $addresses[] = $ip;
            }
        }
    }

    if ($addresses === []) {
        throw new RuntimeException('No local IPv4 addresses detected');
    }

    return array_values(array_unique($addresses));
}

function startProfileMain(array $args): int
{
    try {
        if (count($args) !== 2 ||
            !preg_match(
                '/^[a-z0-9][a-z0-9_-]{0,63}$/D',
                $args[1]
            )) {
            throw new RuntimeException('Invalid server ID');
        }

        $profile = buildStartProfile(
            loadServerRegistry(),
            $args[1],
            getLocalIPv4Addresses()
        );

        echo json_encode(
            $profile,
            JSON_THROW_ON_ERROR
        ) . PHP_EOL;

        return 0;

    } catch (Throwable $e) {
        fwrite(
            STDERR,
            'ERROR - ' . $e->getMessage() . PHP_EOL
        );

        return 1;
    }
}

if (PHP_SAPI !== 'cli') {
    http_response_code(403);
    exit(1);
}

if (realpath($_SERVER['SCRIPT_FILENAME'] ?? '') === __FILE__) {
    exit(startProfileMain($argv));
}

<?php

declare(strict_types=1);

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

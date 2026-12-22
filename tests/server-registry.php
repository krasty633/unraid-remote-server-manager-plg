<?php

declare(strict_types=1);

error_reporting(E_ALL);
ini_set('display_errors', '1');

$repo = dirname(__DIR__);

require_once $repo .
    '/source/usr/local/emhttp/plugins/remote.server.manager/include/servers.php';

$config = json_decode(
    file_get_contents($repo . '/tests/fixtures/servers.json'),
    true,
    512,
    JSON_THROW_ON_ERROR
);

$passed = 0;
$failed = 0;

function test(string $name, callable $callback): void
{
    global $passed, $failed;

    try {
        if ($callback() !== true) {
            throw new RuntimeException('Unexpected result');
        }

        printf("%-48s PASS\n", $name);
        $passed++;

    } catch (Throwable $e) {
        printf("%-48s FAIL\n", $name);
        echo "  " . $e->getMessage() . "\n";
        $failed++;
    }
}

function reject(array $config, string $expected): bool
{
    try {
        validateServerRegistry($config);
    } catch (RuntimeException $e) {
        return str_contains($e->getMessage(), $expected);
    }

    return false;
}

echo "=== Positive Tests ===\n";

test('Valid server registry', function () use ($config) {
    return count(validateServerRegistry($config)) === 3;
});

test('Server lookup', function () use ($config) {
    $registry = validateServerRegistry($config);
    $server = getServerProfile($registry, 'unraid2');

    return $server['management_ip'] === '192.0.2.19'
        && $server['kvm']['port'] === 2
        && $server['kvm']['port_id'] === '1.3';
});

test('Local host protection', function () use ($config) {
    $registry = validateServerRegistry($config);

    return $registry['unraid1']['local_host'] === true
        && $registry['unraid1']['power_management'] === false;
});

test('Remote server power management', function () use ($config) {
    $registry = validateServerRegistry($config);

    return $registry['unraid2']['power_management'] === true;
});

test('Empty registry', function () {
    return validateServerRegistry([
        'schema_version' => 1,
        'servers' => []
    ]) === [];
});

test('Dynamic KVM port count', function () use ($config) {
    $server = $config['servers'][2];

    $server['id'] = 'additional-server';
    $server['management_ip'] = '192.0.2.10';
    $server['kvm']['port'] = 4;
    $server['kvm']['port_id'] = '2.1';
    $server['power_management'] = false;

    $config['servers'][] = $server;

    return count(validateServerRegistry($config)) === 4;
});

echo "\n=== Negative Tests ===\n";

$cases = [
    [
        'Unsupported schema version',
        ['schema_version'],
        99,
        'Unsupported schema version'
    ],
    [
        'Invalid server list',
        ['servers'],
        'invalid',
        'Invalid server list'
    ],
    [
        'Duplicate server ID',
        ['servers', 1, 'id'],
        'unraid1',
        'Duplicate server ID'
    ],
    [
        'Path traversal in server ID',
        ['servers', 0, 'id'],
        '../../etc',
        'Invalid server ID'
    ],
    [
        'Empty server name',
        ['servers', 0, 'name'],
        '',
        'Invalid server name'
    ],
    [
        'Invalid management IP',
        ['servers', 0, 'management_ip'],
        '999.999.999.999',
        'Invalid management IP'
    ],
    [
        'Duplicate management IP',
        ['servers', 1, 'management_ip'],
        '192.0.2.18',
        'Duplicate management IP'
    ],
    [
        'Unsafe WebGUI protocol',
        ['servers', 0, 'webgui_url'],
        'ftp://example.invalid',
        'Unsafe WebGUI URL'
    ],
    [
        'Embedded WebGUI credentials',
        ['servers', 0, 'webgui_url'],
        'https://user:pass@example.invalid',
        'Unsafe WebGUI URL'
    ],
    [
        'Unsupported server OS',
        ['servers', 0, 'os'],
        'unknown',
        'Unsupported server OS'
    ],
    [
        'Invalid boolean flag',
        ['servers', 0, 'enabled'],
        'true',
        'Invalid enabled flag'
    ],
    [
        'Multiple local hosts',
        ['servers', 1, 'local_host'],
        true,
        'Multiple local hosts'
    ],
    [
        'Local host power management enabled',
        ['servers', 0, 'power_management'],
        true,
        'Local host power management prohibited'
    ],
    [
        'Local host remote shutdown enabled',
        ['servers', 0, 'remote_shutdown'],
        ['enabled' => true, 'ssh_port' => 22],
        'Local host remote shutdown prohibited'
    ],
    [
        'Invalid remote shutdown flag',
        ['servers', 2, 'remote_shutdown'],
        ['enabled' => 'true', 'ssh_port' => 22],
        'Invalid remote shutdown settings'
    ],
    [
        'Remote shutdown settings not an object',
        ['servers', 2, 'remote_shutdown'],
        null,
        'Invalid remote shutdown settings'
    ],
    [
        'Invalid SSH port',
        ['servers', 2, 'remote_shutdown'],
        ['enabled' => true, 'ssh_port' => 65536],
        'Invalid remote shutdown settings'
    ],
    [
        'Unsupported KVM provider',
        ['servers', 0, 'kvm', 'provider'],
        'unknown',
        'Unsupported KVM provider'
    ],
    [
        'Duplicate KVM port',
        ['servers', 1, 'kvm', 'port'],
        0,
        'Duplicate KVM assignment'
    ],
    [
        'Duplicate KVM port ID',
        ['servers', 1, 'kvm', 'port_id'],
        '1.1',
        'Duplicate KVM assignment'
    ],
    [
        'Invalid KVM port index',
        ['servers', 0, 'kvm', 'port'],
        -1,
        'Invalid KVM port'
    ],
    [
        'Invalid boot timeout',
        ['servers', 0, 'timeouts', 'boot'],
        0,
        'Invalid boot timeout'
    ]
];

foreach ($cases as [$name, $path, $value, $expected]) {
    test($name, function () use (
        $config,
        $path,
        $value,
        $expected
    ) {
        $modified = $config;
        $target = &$modified;

        foreach ($path as $key) {
            $target = &$target[$key];
        }

        $target = $value;
        unset($target);

        return reject($modified, $expected);
    });
}

echo "\n=== Regression Test Summary ===\n";

printf(
    "Total: %d | Passed: %d | Failed: %d\n",
    $passed + $failed,
    $passed,
    $failed
);

exit($failed === 0 ? 0 : 1);

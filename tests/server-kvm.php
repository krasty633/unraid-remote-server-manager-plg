<?php

declare(strict_types=1);

$repo = dirname(__DIR__);

require_once $repo .
    '/source/usr/local/emhttp/plugins/remote.server.manager/include/kvm-api.php';

$registry = loadServerRegistry(
    $repo . '/tests/fixtures/servers.json'
);

$state = [
    'ok' => true,
    'synced' => true,
    'active_port' => 2,
    'active_id' => '1.3',
    'observed_at' => time(),
    'ports' => [],
    'atx' => [
        'enabled' => true,
        'busy' => false,
        'power' => 'on'
    ]
];

for ($i = 0; $i < 4; $i++) {
    $state['ports'][] = [
        'index' => $i,
        'id' => '1.' . ($i + 1),
        'active' => $i === 2,
        'video_connected' => $i < 3,
        'usb_connected' => $i < 3
    ];
}

$passed = 0;
$failed = 0;

function test(string $name, callable $callback): void
{
    global $passed, $failed;

    try {
        if ($callback() !== true) {
            throw new RuntimeException('Unexpected result');
        }

        printf("%-45s PASS\n", $name);
        $passed++;

    } catch (Throwable $e) {
        printf("%-45s FAIL\n", $name);
        echo "  " . $e->getMessage() . "\n";
        $failed++;
    }
}

function powerStates(array $registry, array $state): array
{
    return array_column(
        buildKvmStatus($registry, $state)['servers'],
        'power',
        'id'
    );
}

function rejected(array $registry, array $state): bool
{
    try {
        buildKvmStatus($registry, $state);
    } catch (RuntimeException $e) {
        return true;
    }

    return false;
}

echo "=== KVM Status Regression Tests ===\n";

test('Selected server power ON', function () use ($registry, $state) {
    return powerStates($registry, $state)['unraid2'] === 'ON';
});

test('Inactive servers not selected', function () use ($registry, $state) {
    $power = powerStates($registry, $state);

    return $power['unraid1'] === 'NOT SELECTED'
        && $power['omv'] === 'NOT SELECTED';
});

test('Selected server power OFF', function () use ($registry, $state) {
    $state['atx']['power'] = 'off';

    return powerStates($registry, $state)['unraid2'] === 'OFF';
});

test('ATX controller unavailable', function () use ($registry, $state) {
    $state['atx']['enabled'] = false;

    return powerStates($registry, $state)['unraid2']
        === 'ATX UNAVAILABLE';
});

test('ATX controller busy', function () use ($registry, $state) {
    $state['atx']['busy'] = true;

    return powerStates($registry, $state)['unraid2'] === 'ATX BUSY';
});

test('Missing ATX response', function () use ($registry, $state) {
    $state['atx'] = null;

    return powerStates($registry, $state)['unraid2'] === 'UNKNOWN';
});

test('Invalid ATX power value', function () use ($registry, $state) {
    $state['atx']['power'] = 'invalid';

    return powerStates($registry, $state)['unraid2'] === 'UNKNOWN';
});

test('Unsynchronized switch rejected', function () use ($registry, $state) {
    $state['synced'] = false;

    return rejected($registry, $state);
});

test('Inconsistent active port rejected', function () use ($registry, $state) {
    $state['active_id'] = '1.1';

    return rejected($registry, $state);
});

test('Duplicate port index rejected', function () use ($registry, $state) {
    $state['ports'][] = $state['ports'][0];

    return rejected($registry, $state);
});

test('Duplicate port ID rejected', function () use ($registry, $state) {
    $state['ports'][1]['id'] = '1.1';

    return rejected($registry, $state);
});

test('Multiple active ports rejected', function () use ($registry, $state) {
    $state['ports'][0]['active'] = true;

    return rejected($registry, $state);
});

test('Registry port mismatch detected', function () use ($registry, $state) {
    $registry['unraid2']['kvm']['port_id'] = '2.3';

    return powerStates($registry, $state)['unraid2']
        === 'PORT MISMATCH';
});

test('Disabled server profile', function () use ($registry, $state) {
    $registry['unraid2']['enabled'] = false;

    return powerStates($registry, $state)['unraid2'] === 'DISABLED';
});

test('Unassigned port selected', function () use ($registry, $state) {
    $state['active_port'] = 3;
    $state['active_id'] = '1.4';
    $state['ports'][2]['active'] = false;
    $state['ports'][3]['active'] = true;

    foreach (powerStates($registry, $state) as $power) {
        if ($power !== 'NOT SELECTED') {
            return false;
        }
    }

    return true;
});

echo "\n=== Regression Test Summary ===\n";

printf(
    "Total: %d | Passed: %d | Failed: %d\n",
    $passed + $failed,
    $passed,
    $failed
);

exit($failed === 0 ? 0 : 1);

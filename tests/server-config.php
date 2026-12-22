<?php

declare(strict_types=1);

require_once __DIR__ .
    '/../source/usr/local/emhttp/plugins/remote.server.manager' .
    '/include/server-config-api.php';

$directory = sys_get_temp_dir() .
    '/rsm-config-test-' . bin2hex(random_bytes(8));

if (!mkdir($directory, 0700)) {
    throw new RuntimeException('Unable to create test directory');
}

$path = $directory . '/servers.json';
$passed = 0;

function check(bool $condition, string $name): void
{
    global $passed;

    if (!$condition) {
        throw new RuntimeException("FAIL - $name");
    }

    $passed++;
    echo "PASS - $name\n";
}

function expectException(
    callable $callback,
    string $expected,
    string $name
): void {
    try {
        $callback();
    } catch (Throwable $e) {
        check($e instanceof $expected, $name);
        return;
    }

    throw new RuntimeException("FAIL - $name");
}

$config = [
    'schema_version' => 1,
    'servers' => [
        [
            'id' => 'test-server',
            'name' => 'Test Server',
            'management_ip' => '192.0.2.10',
            'webgui_url' => 'https://192.0.2.10',
            'os' => 'unraid',
            'enabled' => true,
            'local_host' => false,
            'power_management' => true,
            'remote_shutdown' => [
                'enabled' => false,
                'ssh_port' => 22
            ],
            'kvm' => [
                'provider' => 'glinet-kvm',
                'port' => 0,
                'port_id' => '1.1'
            ],
            'timeouts' => [
                'boot' => 300,
                'shutdown' => 300,
                'poll_interval' => 5
            ]
        ]
    ]
];

try {
    $localIps = ['192.0.2.100'];

    $local = $config['servers'][0];
    $local['id'] = 'local-host';
    $local['name'] = 'Local Host';
    $local['management_ip'] = '192.0.2.100';
    $local['webgui_url'] = 'https://192.0.2.100';
    $local['local_host'] = true;
    $local['power_management'] = false;
    $local['kvm']['port'] = 1;
    $local['kvm']['port_id'] = '1.2';

    $protected = $config;
    $protected['servers'][] = $local;

    $proposed = $protected;
    $proposed['servers'][1]['name'] = 'Renamed Local Host';

    validateRegistryTransition(
        $protected, $proposed, $localIps
    );

    check(true, 'Local Host rename allowed');

    $cases = [
        'Local Host removal rejected' => function ($c) {
            array_pop($c['servers']);
            return $c;
        },
        'Local Host ID change rejected' => function ($c) {
            $c['servers'][1]['id'] = 'different-host';
            return $c;
        },
        'Local Host port index change rejected' => function ($c) {
            $c['servers'][1]['kvm']['port'] = 2;
            return $c;
        },
        'Local Host port ID change rejected' => function ($c) {
            $c['servers'][1]['kvm']['port_id'] = '1.3';
            return $c;
        },
        'Local Host flag removal rejected' => function ($c) {
            $c['servers'][1]['local_host'] = false;
            return $c;
        },
        'Local Host foreign IP rejected' => function ($c) {
            $c['servers'][1]['management_ip'] = '192.0.2.101';
            return $c;
        },
        'Local IP power management rejected' => function ($c) {
            $c['servers'][0]['management_ip'] = '192.0.2.100';
            return $c;
        },
        'Local IP remote shutdown rejected' => function ($c) {
            $c['servers'][0]['management_ip'] = '192.0.2.100';
            $c['servers'][0]['power_management'] = false;
            $c['servers'][0]['remote_shutdown']['enabled'] = true;
            return $c;
        },
        'Local Host power management rejected' => function ($c) {
            $c['servers'][1]['power_management'] = true;
            return $c;
        }
    ];

    foreach ($cases as $name => $modify) {
        expectException(
            fn() => validateRegistryTransition(
                $protected,
                $modify($protected),
                $localIps
            ),
            RegistryBlocked::class,
            $name
        );
    }

    $proposed = $protected;
    array_shift($proposed['servers']);

    validateRegistryTransition(
        $protected, $proposed, $localIps
    );

    check(true, 'Remote server removal allowed');

    validateRegistryTransition(
        $proposed, $protected, $localIps
    );

    check(true, 'Remote server addition allowed');

    $original = json_encode(
        $config,
        JSON_PRETTY_PRINT | JSON_THROW_ON_ERROR
    ) . "\n";

    // Saved before remote shutdown existed: off, default SSH port.
    $legacy = $config;
    unset($legacy['servers'][0]['remote_shutdown']);
    writeRegistryFile($path, json_encode($legacy, JSON_THROW_ON_ERROR));

    check(
        readRegistryConfiguration($path)['config'] === $config,
        'Older configuration read with remote shutdown off'
    );

    writeRegistryFile($path, $original);

    check(
        file_get_contents($path) === $original,
        'Initial registry write'
    );

    clearstatcache(true, $path);

    check(
        (fileperms($path) & 0777) === 0600,
        'Registry file permissions'
    );

    $current = readRegistryConfiguration($path);

    check(
        $current['config'] === $config,
        'Read and normalize registry'
    );

    check(
        $current['revision'] === hash('sha256', $original),
        'SHA-256 revision'
    );

    $result = saveRegistryConfiguration(
        $config,
        $current['revision'],
        $path
    );

    check(
        $result['ok'] && !$result['changed'],
        'Unchanged configuration detected'
    );

    check(
        !file_exists($path . '.bak'),
        'No backup created for unchanged configuration'
    );

    check(
        file_get_contents($path) === $original,
        'Unchanged registry preserved'
    );

    $updated = $config;
    $updated['servers'][0]['name'] = 'Renamed Server';

    $result = saveRegistryConfiguration(
        $updated,
        $current['revision'],
        $path
    );

    check(
        $result['ok'] && $result['changed'],
        'Updated configuration saved'
    );

    check(
        readRegistryConfiguration($path)['config'] === $updated,
        'Updated configuration verified'
    );

    check(
        file_get_contents($path . '.bak') === $original,
        'Backup integrity'
    );

    clearstatcache(true, $path . '.bak');

    check(
        (fileperms($path . '.bak') & 0777) === 0600,
        'Backup file permissions'
    );

    $saved = file_get_contents($path);
    $backup = file_get_contents($path . '.bak');
    $revision = $result['revision'];

    check(
        $revision === hash('sha256', $saved),
        'Updated revision verified'
    );

    expectException(
        fn() => saveRegistryConfiguration(
            $config,
            $current['revision'],
            $path
        ),
        RegistryConflict::class,
        'Stale revision rejected'
    );

    $invalid = $updated;
    $invalid['servers'][0]['management_ip'] = 'invalid';

    expectException(
        fn() => saveRegistryConfiguration(
            $invalid,
            $revision,
            $path
        ),
        RuntimeException::class,
        'Invalid management IP rejected'
    );

    $invalid = $updated;
    $invalid['servers'][0]['local_host'] = true;

    expectException(
        fn() => saveRegistryConfiguration(
            $invalid,
            $revision,
            $path
        ),
        RuntimeException::class,
        'Local host power management rejected'
    );

    $invalid = $updated;
    $invalid['servers'][] = $invalid['servers'][0];

    expectException(
        fn() => saveRegistryConfiguration(
            $invalid,
            $revision,
            $path
        ),
        RuntimeException::class,
        'Duplicate server rejected'
    );

    check(
        file_get_contents($path) === $saved,
        'Registry preserved after rejected saves'
    );

    check(
        file_get_contents($path . '.bak') === $backup,
        'Backup preserved after rejected saves'
    );

    $added = $updated;
    $server = $added['servers'][0];

    $server['id'] = 'second-server';
    $server['name'] = 'Second Server';
    $server['management_ip'] = '192.0.2.11';
    $server['webgui_url'] = 'https://192.0.2.11';
    $server['kvm']['port'] = 1;
    $server['kvm']['port_id'] = '1.2';
    $server['power_management'] = false;

    $added['servers'][] = $server;

    $result = saveRegistryConfiguration(
        $added,
        $revision,
        $path
    );

    check(
        count(readRegistryConfiguration($path)['config']['servers']) === 2,
        'Add server'
    );

    check(
        file_get_contents($path . '.bak') === $saved,
        'Backup rotated to previous revision'
    );

    $result = saveRegistryConfiguration(
        $updated,
        $result['revision'],
        $path
    );

    check(
        count(readRegistryConfiguration($path)['config']['servers']) === 1,
        'Remove server'
    );

    $result = saveRegistryConfiguration(
        ['schema_version' => 1, 'servers' => []],
        $result['revision'],
        $path
    );

    check(
        readRegistryConfiguration($path)['config']['servers'] === [],
        'Empty registry supported'
    );

    check(
        glob($directory . '/.registry-*') === [],
        'No temporary files remaining'
    );

    check(
        readRegistryConfiguration(
            $directory . '/missing.json'
        )['config']['servers'] === [],
        'Missing registry read as empty for the first setup'
    );

    expectException(
        fn() => readRegistryConfiguration(
            $directory . '/missing/servers.json'
        ),
        RuntimeException::class,
        'Unavailable registry directory rejected'
    );

    writeRegistryFile($path, '{invalid json');

    expectException(
        fn() => readRegistryConfiguration($path),
        JsonException::class,
        'Corrupted registry rejected'
    );

    echo "\nSUCCESS - $passed configuration tests passed\n";

} finally {
    foreach (scandir($directory) as $file) {
        if ($file !== '.' && $file !== '..') {
            unlink($directory . '/' . $file);
        }
    }

    rmdir($directory);
}

<?php

declare(strict_types=1);

require __DIR__ .
    '/../source/usr/local/emhttp/plugins/' .
    'remote.server.manager/include/jobs.php';

$directory = sys_get_temp_dir() .
    '/rsm-pending-' . bin2hex(random_bytes(8));

if (!mkdir($directory, 0700)) {
    throw new RuntimeException('Unable to create test directory');
}

function checkPending(
    bool $expected,
    string $directory,
    string $mountpoint,
    string $description
): void {
    $actual = hasPendingPowerOperation(
        $directory,
        $mountpoint
    );

    if ($actual !== $expected) {
        throw new RuntimeException('FAIL - ' . $description);
    }

    echo 'PASS - ' . $description . PHP_EOL;
}

try {
    checkPending(
        false, $directory, '/',
        'No pending operation'
    );

    foreach ([
        'server-start.pending',
        'unraid2-start.pending',
        'unraid2-stop.pending'
    ] as $marker) {
        $path = $directory . '/' . $marker;

        touch($path);

        checkPending(
            true, $directory, '/',
            'Detected ' . $marker
        );

        unlink($path);
    }

    checkPending(
        false, $directory, '/',
        'Pending markers removed'
    );

    checkPending(
        true, $directory . '/missing', '/',
        'Missing storage directory blocks power'
    );

    checkPending(
        true, $directory, $directory,
        'Unmounted storage blocks power'
    );

    $link = $directory . '/server-start.pending';

    symlink($directory . '/missing-target', $link);

    checkPending(
        true, $directory, '/',
        'Dangling pending symlink blocks power'
    );

    unlink($link);

    echo PHP_EOL;
    echo 'SUCCESS - All 8 pending status tests passed' . PHP_EOL;

} finally {
    foreach (glob($directory . '/*') ?: [] as $file) {
        unlink($file);
    }

    rmdir($directory);
}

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

$passed = 0;

function checkPending(
    bool $expected,
    string $directory,
    string $mountpoint,
    string $description
): void {
    global $passed;

    $actual = hasPendingPowerOperation(
        $directory,
        $mountpoint
    );

    if ($actual !== $expected) {
        throw new RuntimeException('FAIL - ' . $description);
    }

    $passed++;

    echo 'PASS - ' . $description . PHP_EOL;
}

$marker = $directory . '/server-start.pending';
$target = $directory . '/target';
$stateLink = $directory . '/state-link';

try {
    checkPending(
        false, $directory, '/',
        'No pending operation'
    );

    touch($marker);

    checkPending(
        true, $directory, '/',
        'Empty pending marker blocks power'
    );

    file_put_contents($marker, '{"server_id":"test"}');

    checkPending(
        true, $directory, '/',
        'Populated pending marker blocks power'
    );

    unlink($marker);

    checkPending(
        false, $directory, '/',
        'Removed pending marker clears state'
    );

    checkPending(
        true, $directory . '/missing', '/',
        'Missing state directory blocks power'
    );

    checkPending(
        true, $directory, $directory,
        'Unmounted storage blocks power'
    );

    symlink($directory . '/missing-target', $marker);

    checkPending(
        true, $directory, '/',
        'Dangling pending symlink blocks power'
    );

    unlink($marker);

    touch($target);
    symlink($target, $marker);

    checkPending(
        true, $directory, '/',
        'Valid pending symlink blocks power'
    );

    unlink($marker);

    mkdir($marker);

    checkPending(
        true, $directory, '/',
        'Directory at pending path blocks power'
    );

    rmdir($marker);

    symlink($directory, $stateLink);

    checkPending(
        true, $stateLink, '/',
        'Symlinked state directory blocks power'
    );

    unlink($stateLink);

    checkPending(
        true, $target, '/',
        'Regular file as state directory blocks power'
    );

    unlink($target);

    checkPending(
        false, $directory, '/',
        'Clean state permits operations'
    );

    echo PHP_EOL;
    echo "SUCCESS - All $passed pending status tests passed";
    echo PHP_EOL;

} finally {
    foreach (glob($directory . '/*') ?: [] as $file) {
        if (is_link($file) || is_file($file)) {
            unlink($file);
        } elseif (is_dir($file)) {
            rmdir($file);
        }
    }

    rmdir($directory);
}

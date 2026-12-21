<?php

declare(strict_types=1);

require_once __DIR__ . '/jobs.php';
require_once __DIR__ . '/server-config-api.php';

/**
 * Remove the pending marker after the user has checked the server.
 *
 * No power command is sent. The marker is kept as
 * server-start.resolved.json for reference.
 */
function resolvePendingOperation(
    string $expected,
    string $directory = RSM_STATE_DIR
): array {
    $pending = readPendingOperation($directory);

    if ($pending === null) {
        throw new RegistryConflict('No pending power operation');
    }

    if (!$pending['resolvable']) {
        throw new RegistryBlocked(
            'Pending marker is not a regular file. Remove it manually.'
        );
    }

    $actual = $pending['started_at'] === null
        ? ''
        : (string) $pending['started_at'];

    if (!hash_equals($actual, $expected)) {
        throw new RegistryConflict(
            'Pending operation changed. Refresh status.'
        );
    }

    $path = $directory . '/server-start.pending';
    $resolved = $directory . '/server-start.resolved.json';

    if (!rename($path, $resolved)) {
        throw new RuntimeException('Unable to resolve pending marker');
    }

    $output = [];
    $exitCode = 0;

    exec(
        'sync -f -- ' . escapeshellarg($directory),
        $output,
        $exitCode
    );

    if ($exitCode !== 0) {
        throw new RuntimeException(
            'Pending marker resolution could not be persisted'
        );
    }

    error_log(
        'Remote Server Manager: pending start of ' .
        ($pending['server_id'] ?? 'unknown server') .
        ' resolved manually'
    );

    return [
        'ok' => true,
        'resolved' => true,
        'server_id' => $pending['server_id']
    ];
}

function pendingResolve(): never
{
    $expected = $_POST['started_at'] ?? null;

    if (!is_string($expected) ||
        !preg_match('/^([0-9]{1,20})?$/D', $expected)) {
        respond([
            'ok' => false,
            'error' => 'Invalid pending resolution request'
        ], 400);
    }

    try {
        $response = withRegistryLocks(
            fn() => resolvePendingOperation($expected),
            true
        );

    } catch (RegistryConflict | RegistryBlocked $e) {
        respond([
            'ok' => false,
            'error' => $e->getMessage()
        ], 409);

    } catch (Throwable $e) {
        error_log(
            'Remote Server Manager: ' . $e->getMessage()
        );

        respond([
            'ok' => false,
            'error' => 'Unable to resolve pending operation'
        ], 503);
    }

    respond($response);
}

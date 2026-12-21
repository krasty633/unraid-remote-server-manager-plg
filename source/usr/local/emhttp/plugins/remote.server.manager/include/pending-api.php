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
    requireBootStorage();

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

/**
 * Run a callback while holding the worker and management locks.
 * Unlike withRegistryLocks() a pending marker does not block.
 */
function withOperationLocks(callable $callback): array
{
    ensureRuntime();

    $worker = fopen(RSM_RUNTIME . '/worker.lock', 'c');

    if ($worker === false) {
        throw new RuntimeException('Worker lock unavailable');
    }

    try {
        if (!flock($worker, LOCK_EX | LOCK_NB)) {
            throw new RegistryBlocked('Operation in progress');
        }

        $management = fopen(RSM_MANAGEMENT_LOCK, 'c');

        if ($management === false) {
            throw new RuntimeException('Management lock unavailable');
        }

        try {
            if (!flock($management, LOCK_EX | LOCK_NB)) {
                throw new RegistryBlocked('KVM operation in progress');
            }

            return $callback();

        } finally {
            fclose($management);
        }

    } finally {
        fclose($worker);
    }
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
        $response = withOperationLocks(
            fn() => resolvePendingOperation($expected)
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

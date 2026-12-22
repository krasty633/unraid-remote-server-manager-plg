<?php

declare(strict_types=1);

require_once __DIR__ . "/settings.php";


const RSM_RUNTIME = '/run/remote-server-manager';
const RSM_LAUNCHER = '/usr/local/emhttp/plugins/remote.server.manager/scripts/launcher.sh';
const RSM_STATE_DIR =
    '/boot/config/plugins/remote.server.manager/state';

function ensureRuntime(): void
{
    umask(0077);

    if (!is_dir(RSM_RUNTIME)) {
        if (!@mkdir(RSM_RUNTIME, 0700) && !is_dir(RSM_RUNTIME)) {
            respond([
                'ok' => false,
                'error' => 'Runtime directory unavailable'
            ], 503);
        }
    }
}

/**
 * Acquire an exclusive lock, waiting up to $seconds for short-lived
 * holders such as status requests to release it.
 */
function acquireLock($handle, float $seconds): bool
{
    $deadline = microtime(true) + $seconds;

    while (true) {
        if (flock($handle, LOCK_EX | LOCK_NB)) {
            return true;
        }

        if (microtime(true) >= $deadline) {
            return false;
        }

        usleep(100000);
    }
}

/**
 * Lock wait in seconds. The environment override exists for tests.
 */
function lockWait(string $name, float $default): float
{
    $value = getenv($name);

    return is_string($value) && is_numeric($value)
        ? max(0.0, (float) $value)
        : $default;
}

function readJob(): array
{
    $file = RSM_RUNTIME . '/operation.json';

    if (!is_file($file)) {
        return ['status' => 'idle'];
    }

    $state = json_decode((string) file_get_contents($file), true);

    return is_array($state)
        ? $state
        : ['status' => 'unknown'];
}

/**
 * Read an archived power operation, or null if it is unusable.
 */
function readHistoryRecord(string $file): ?array
{
    if (!is_file($file) || is_link($file) || !is_readable($file) ||
        filesize($file) > 1048576) {
        return null;
    }

    $history = json_decode((string) @file_get_contents($file), true);

    if (!is_array($history) ||
        !is_array($history['job'] ?? null) ||
        !is_string($history['log'] ?? null)) {
        return null;
    }

    return $history;
}

/**
 * Files of the persistent history by record name, newest first.
 * The names start with the zero-padded start time.
 */
function persistentHistoryFiles(): array
{
    $directory = dirname(RSM_STATE_DIR) . '/history';
    $files = [];

    foreach (is_dir($directory) ? (@scandir($directory) ?: []) : [] as $entry) {
        if (preg_match(
            '/^([0-9]{12}-[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})\.json$/D',
            $entry,
            $match
        )) {
            $files[$match[1]] = $directory . '/' . $entry;
        }
    }

    krsort($files, SORT_STRING);

    return $files;
}

/**
 * The last power operation. After a reboot the runtime copy is gone,
 * so the newest readable record on the flash drive is used.
 */
function readPowerHistory(): ?array
{
    $file = RSM_RUNTIME . '/last-power.json';

    if (file_exists($file) || is_link($file)) {
        return readHistoryRecord($file);
    }

    foreach (persistentHistoryFiles() as $file) {
        $history = readHistoryRecord($file);

        if ($history !== null) {
            return $history;
        }
    }

    return null;
}

function jobStatus(): never
{
    ensureRuntime();

    $lock = fopen(RSM_RUNTIME . '/worker.lock', 'c');

    if ($lock === false) {
        respond([
            'ok' => false,
            'error' => 'Worker lock unavailable'
        ], 503);
    }

    // A shared lock is enough to detect a running worker and does
    // not block concurrent status requests from other tabs.
    $available = flock($lock, LOCK_SH | LOCK_NB);
    $active = !$available;

    $state = readJob();

    if (!$active && in_array(
        $state['status'] ?? '',
        ['queued', 'running'],
        true
    )) {
        $state['status'] = 'interrupted';
    }

    $logFile = RSM_RUNTIME . '/operation.log';

    $log = is_file($logFile)
        ? (string) file_get_contents($logFile)
        : '';


    $lastPower = readPowerHistory();
    $safety = RSM_RUNTIME . "/power-enabled";
    clearstatcache(true, $safety);
    $persistentState = readPowerSettingState();

    if (is_link($safety)) {
        $runtimeState = 'invalid';
    } elseif (is_file($safety)) {
        $runtimeState = 'present';
    } elseif (file_exists($safety)) {
        $runtimeState = 'invalid';
    } else {
        $runtimeState = 'absent';
    }

    $powerEnabled =
        $persistentState === 'enabled' &&
        $runtimeState === 'present';

    $powerPending = hasPendingPowerOperation();
    $pendingOperation = $powerPending
        ? readPendingOperation()
        : null;

    if ($available) {
        flock($lock, LOCK_UN);
    }

    fclose($lock);

    respond([
        'ok' => true,
        'active' => $active,
        'job' => $state,
        'last_power' => $lastPower,
        'power_enabled' => $powerEnabled,
        'power_persistent_state' => $persistentState,
        'power_runtime_state' => $runtimeState,
        'power_pending' => $powerPending,
        'pending_operation' => $pendingOperation,
        'log' => $log,
        'timestamp' => time()
    ]);
}

function startJob(): never
{
    ensureRuntime();

    $action = $_POST['operation'] ?? '';

    if (!in_array($action, ['server_start', 'server_shutdown'], true)) {
        respond([
            'ok' => false,
            'error' => 'Invalid operation'
        ], 400);
    }

    // The lowercase "y" typed by the user.
    if ($action === 'server_shutdown' &&
        ($_POST['confirmation'] ?? null) !== 'y') {
        respond([
            'ok' => false,
            'error' => 'Shutdown not confirmed'
        ], 400);
    }

    $serverId = $_POST['server_id'] ?? null;
    $revision = $_POST['revision'] ?? null;

    if (!is_string($revision) ||
        !preg_match('/^[a-f0-9]{64}$/D', $revision)) {
        respond([
            'ok' => false,
            'error' => 'Invalid configuration revision'
        ], 400);
    }

    if (!is_string($serverId) ||
        !preg_match('/^[a-z0-9][a-z0-9_-]{0,63}$/D', $serverId)) {
        respond([
            'ok' => false,
            'error' => 'Invalid server ID'
        ], 400);
    }

    if (!is_readable(RSM_LAUNCHER)) {
        respond([
            'ok' => false,
            'error' => 'Launcher unavailable'
        ], 503);
    }

    $output = [];
    $exitCode = 0;

    // The launcher acquires and transfers the exclusive lock.
    exec(
        '/bin/bash ' . escapeshellarg(RSM_LAUNCHER) .
        ' ' . escapeshellarg($action) .
        ' ' . escapeshellarg($serverId) .
        ' ' . escapeshellarg($revision) .
        ' 2>&1',
        $output,
        $exitCode
    );

    if ($exitCode === 79) {
        respond([
            'ok' => false,
            'error' => 'Configuration changed. Refresh server overview.'
        ], 409);
    }

    if ($exitCode === 75) {
        respond([
            'ok' => false,
            'error' => 'Another operation is running'
        ], 409);
    }

    if ($exitCode === 76) {
        respond([
            'ok' => false,
            'error' => 'Power preconditions not satisfied. Refresh server status.'
        ], 409);
    }

    if ($exitCode === 77) {
        respond([
            'ok' => false,
            'error' => 'Power operations are disabled by the safety switch.'
        ], 403);
    }

    if ($exitCode === 78) {
        respond([
            "ok" => false,
            "error" => "Power history archival failed. Existing runtime data preserved.",
            "exit_code" => 78
        ], 503);
    }

    if ($exitCode !== 0) {
        respond([
            'ok' => false,
            'error' => 'Job reservation failed',
            'exit_code' => $exitCode
        ], 503);
    }

    $jobId = trim(implode("\n", $output));

    if (!preg_match(
        '/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/D',
        $jobId
    )) {
        respond([
            'ok' => false,
            'error' => 'Invalid job reservation response'
        ], 503);
    }

    respond([
        'ok' => true,
        'message' => 'Job reserved',
        'job_id' => $jobId
    ], 202);
}

function hasPendingPowerOperation(
    string $directory = '/boot/config/plugins/remote.server.manager/state',
    string $mountpoint = '/boot'
): bool {
    $output = [];
    $exitCode = 0;

    exec(
        'mountpoint -q -- ' . escapeshellarg($mountpoint),
        $output,
        $exitCode
    );

    clearstatcache(true, $directory);

    if ($exitCode !== 0 ||
        !is_dir($directory) ||
        is_link($directory) ||
        !is_readable($directory) ||
        !is_executable($directory)) {
        return true;
    }

    $path = $directory . '/server-start.pending';

    clearstatcache(true, $path);

    return file_exists($path) || is_link($path);
}

/**
 * Describe the pending power operation marker, if any.
 *
 * Returns null when no marker exists. Otherwise returns the marker
 * details shown to the user before a manual resolution.
 */
function readPendingOperation(
    string $directory = RSM_STATE_DIR
): ?array {
    $path = $directory . '/server-start.pending';

    clearstatcache(true, $path);

    if (!file_exists($path) && !is_link($path)) {
        return null;
    }

    if (is_link($path) || !is_file($path)) {
        return [
            'resolvable' => false,
            'server_id' => null,
            'started_at' => null
        ];
    }

    $marker = json_decode(
        (string) @file_get_contents($path),
        true
    );

    $serverId = is_array($marker) &&
        is_string($marker['server_id'] ?? null) &&
        preg_match('/^[a-z0-9][a-z0-9_-]{0,63}$/D', $marker['server_id'])
        ? $marker['server_id']
        : null;

    $startedAt = is_array($marker) &&
        is_int($marker['started_at'] ?? null)
        ? $marker['started_at']
        : null;

    return [
        'resolvable' => true,
        'server_id' => $serverId,
        'started_at' => $startedAt
    ];
}

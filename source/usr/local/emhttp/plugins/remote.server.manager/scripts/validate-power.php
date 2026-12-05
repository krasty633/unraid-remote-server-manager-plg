<?php

declare(strict_types=1);

require_once __DIR__ . '/../include/status.php';

const RUNTIME = '/run/remote-server-manager';

$action = $argv[1] ?? '';

if (!in_array($action, ['start', 'stop'], true)) {
    exit(64);
}

$stateFile = RUNTIME . '/operation.json';
$logFile = RUNTIME . '/operation.log';

if (!is_readable($stateFile) || !is_readable($logFile)) {
    exit(76);
}

$job = json_decode(
    (string) file_get_contents($stateFile),
    true
);

if (!is_array($job)) {
    exit(76);
}

$log = (string) file_get_contents($logFile);

$status = parseServerStatus($job, $log, false);

if ($status === null) {
    exit(76);
}

$allowed = match ($action) {
    'start' => $status['can_start'],
    'stop'  => $status['can_stop']
};

exit($allowed === true ? 0 : 76);

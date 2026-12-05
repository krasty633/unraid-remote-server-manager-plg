<?php

declare(strict_types=1);

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');
header('X-Content-Type-Options: nosniff');

function respond(array $data, int $code = 200): never
{
    http_response_code($code);
    echo json_encode(
        $data,
        JSON_INVALID_UTF8_SUBSTITUTE | JSON_UNESCAPED_SLASHES
    );
    exit;
}

// Accept POST requests only.
if (($_SERVER['REQUEST_METHOD'] ?? '') !== 'POST') {
    header('Allow: POST');
    respond(['ok' => false, 'error' => 'Method not allowed'], 405);
}

// Require the native Unraid request validation.
if (!function_exists('csrf_terminate')) {
    respond(['ok' => false, 'error' => 'Request validation unavailable'], 503);
}

require_once __DIR__ . "/jobs.php";
require_once __DIR__ . "/server-api.php";
require_once __DIR__ . "/network.php";
require_once __DIR__ . "/kvm-api.php";
require_once __DIR__ . "/kvm-switch-api.php";
require_once __DIR__ . "/server-config-api.php";

switch ($_POST["action"] ?? "") {
    case "server_config_get":
        serverConfigGet();
        break;
    case "server_config_save":
        serverConfigSave();
        break;
    case "server_kvm_switch":
        serverKvmSwitch();
        break;
    case "server_kvm":
        serverKvmStatus();
        break;
    case "server_network":
        serverNetworkStatus();
        break;
    case "server_list":
        serverList();
        break;
    case "job_start":
        startJob();
        break;
    case "job_status":
        jobStatus();
        break;
}

// Explicit action allowlist.
$action = $_POST['action'] ?? '';

if ($action !== 'status') {
    respond(['ok' => false, 'error' => 'Invalid action'], 400);
}

// Fixed backend path. No user-controlled shell arguments.
$script = '/boot/config/kvm/unraid2-control.sh';

if (!is_readable($script)) {
    respond(['ok' => false, 'error' => 'Management script unavailable'], 503);
}

$output = [];
$exitCode = 0;

exec(
    '/bin/bash ' . escapeshellarg($script) . ' status 2>&1',
    $output,
    $exitCode
);

$log = implode("\n", $output);

if ($exitCode !== 0) {
    respond([
        'ok' => false,
        'error' => 'Status request failed',
        'exit_code' => $exitCode,
        'log' => $log
    ], 503);
}

$patterns = [
    'power'   => '/Power State:\s*(on|off)\s*$/m',
    'network' => '/Network:\s*(ONLINE|OFFLINE)\s*$/m',
    'enabled' => '/ATX Enabled:\s*(true|false)\s*$/m',
    'busy'    => '/ATX Busy:\s*(true|false)\s*$/m'
];

$status = [];

foreach ($patterns as $key => $pattern) {
    if (!preg_match($pattern, $log, $matches)) {
        respond([
            'ok' => false,
            'error' => 'Incomplete status response',
            'log' => $log
        ], 502);
    }

    $status[$key] = $matches[1];
}

respond([
    'ok' => true,
    'server' => 'Unraid2',
    'power' => $status['power'],
    'network' => $status['network'],
    'atx_enabled' => $status['enabled'] === 'true',
    'atx_busy' => $status['busy'] === 'true',
    'start_pending' => str_contains($log, 'Previous start operation pending'),
    'stop_pending' => str_contains($log, 'Previous shutdown operation pending'),
    'timestamp' => date('Y-m-d H:i:s'),
    'log' => $log
]);

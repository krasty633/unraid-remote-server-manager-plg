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
require_once __DIR__ . "/settings-api.php";
require_once __DIR__ . "/pending-api.php";
require_once __DIR__ . "/history-api.php";
require_once __DIR__ . "/kvm-settings-api.php";
require_once __DIR__ . "/shutdown-api.php";

switch ($_POST["action"] ?? "") {
    case "shutdown_precheck":
        shutdownPrecheck();
        break;
    case "shutdown_setup_get":
        shutdownSetupGet();
        break;
    case "shutdown_setup_test":
        shutdownSetupTest();
        break;
    case "kvm_settings_get":
        kvmSettingsGet();
        break;
    case "kvm_settings_test":
        kvmSettingsTest();
        break;
    case "kvm_settings_save":
        kvmSettingsSave();
        break;
    case "history_list":
        historyList();
        break;
    case "history_log":
        historyLog();
        break;
    case "pending_resolve":
        pendingResolve();
        break;
    case "power_settings_save":
        powerSettingsSave();
        break;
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

respond(['ok' => false, 'error' => 'Invalid action'], 400);

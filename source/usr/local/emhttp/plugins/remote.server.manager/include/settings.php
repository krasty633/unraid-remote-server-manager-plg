<?php

declare(strict_types=1);

const RSM_SETTINGS_FILE =
    '/boot/config/plugins/remote.server.manager/settings.json';

function readPowerSettingState(
    string $path = RSM_SETTINGS_FILE,
    string $mountpoint = '/boot'
): string {
    $output = [];
    $exitCode = 0;

    exec(
        'mountpoint -q -- ' . escapeshellarg($mountpoint),
        $output,
        $exitCode
    );

    if ($exitCode !== 0) {
        return 'unavailable';
    }

    $directory = dirname($path);

    clearstatcache(true, $directory);
    clearstatcache(true, $path);

    if (!is_dir($directory) ||
        is_link($directory) ||
        !is_readable($directory) ||
        !is_executable($directory)) {
        return 'unavailable';
    }

    if (is_link($path)) {
        return 'invalid';
    }

    if (!file_exists($path)) {
        return 'missing';
    }

    if (!is_file($path)) {
        return 'invalid';
    }

    if (!is_readable($path)) {
        return 'unavailable';
    }

    $content = @file_get_contents($path);

    if ($content === false) {
        return 'unavailable';
    }

    try {
        $settings = json_decode(
            $content,
            false,
            512,
            JSON_THROW_ON_ERROR
        );
    } catch (JsonException $e) {
        return 'invalid';
    }

    if (!is_object($settings) ||
        ($settings->schema_version ?? null) !== 1 ||
        !is_bool($settings->power_enabled ?? null)) {
        return 'invalid';
    }

    return $settings->power_enabled
        ? 'enabled'
        : 'disabled';
}

function readPowerSetting(
    string $path = RSM_SETTINGS_FILE,
    string $mountpoint = '/boot'
): bool {
    return readPowerSettingState($path, $mountpoint) === 'enabled';
}

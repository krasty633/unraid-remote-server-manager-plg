<?php

declare(strict_types=1);

require_once __DIR__ . '/settings.php';
require_once __DIR__ . '/server-config-api.php';

function savePowerSetting(bool $enabled): array
{
    $path = RSM_SETTINGS_FILE;
    $directory = dirname($path);
    $marker = RSM_RUNTIME . '/power-enabled';

    requireBootStorage();

    clearstatcache(true, $directory);
    clearstatcache(true, $path);
    clearstatcache(true, $marker);

    if (!is_dir($directory) ||
        is_link($directory) ||
        !is_writable($directory)) {
        throw new RuntimeException(
            'Settings directory unavailable'
        );
    }

    if (is_link($path) ||
        (file_exists($path) && !is_file($path))) {
        throw new RuntimeException(
            'Invalid settings file'
        );
    }

    if (file_exists($marker) || is_link($marker)) {
        if (!unlink($marker)) {
            throw new RuntimeException(
                'Unable to remove runtime power marker'
            );
        }
    }

    clearstatcache(true, $marker);

    if (file_exists($marker) || is_link($marker)) {
        throw new RuntimeException(
            'Runtime power marker still present'
        );
    }

    try {
        $content = json_encode([
            'schema_version' => 1,
            'power_enabled' => $enabled
        ], JSON_PRETTY_PRINT | JSON_THROW_ON_ERROR) . "\n";

        requireBootStorage();

        writeRegistryFile($path, $content);

        $output = [];
        $exitCode = 0;

        exec(
            'sync -f -- ' . escapeshellarg($directory),
            $output,
            $exitCode
        );

        if ($exitCode !== 0) {
            throw new RuntimeException(
                'Settings persistence could not be confirmed'
            );
        }

        requireBootStorage();

        clearstatcache(true, $path);

        if (is_link($path) ||
            !is_file($path) ||
            file_get_contents($path) !== $content ||
            readPowerSetting() !== $enabled) {
            throw new RuntimeException(
                'Settings verification failed'
            );
        }

        if ($enabled) {
            $handle = @fopen($marker, 'x');

            if ($handle === false) {
                throw new RuntimeException(
                    'Unable to create runtime power marker'
                );
            }

            fclose($handle);

            if (!chmod($marker, 0600)) {
                throw new RuntimeException(
                    'Unable to secure runtime power marker'
                );
            }
        }

        clearstatcache(true, $marker);

        $effective = is_file($marker) &&
            !is_link($marker) &&
            readPowerSetting();

        if ($effective !== $enabled) {
            throw new RuntimeException(
                'Effective power state verification failed'
            );
        }

        return [
            'ok' => true,
            'power_enabled' => $effective,
            'persistent' => true
        ];

    } catch (Throwable $e) {
        clearstatcache(true, $marker);

        if (file_exists($marker) || is_link($marker)) {
            if (!@unlink($marker)) {
                throw new RuntimeException(
                    'Settings update failed and runtime state is uncertain',
                    0,
                    $e
                );
            }
        }

        throw new RuntimeException(
            'Settings update failed. Runtime power management disabled. ' .
            'Persistent state may be uncertain.',
            0,
            $e
        );
    }
}

function powerSettingsSave(): never
{
    $value = $_POST['power_enabled'] ?? null;

    if ($value !== '1' && $value !== '0') {
        respond([
            'ok' => false,
            'error' => 'Invalid power settings request'
        ], 400);
    }

    try {
        $response = withRegistryLocks(
            fn() => savePowerSetting($value === '1')
        );

    } catch (RegistryBlocked $e) {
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
            'error' => 'Unable to confirm power settings update. ' .
                'Check runtime and persistent state before rebooting.'
        ], 503);
    }

    respond($response);
}

<?php

declare(strict_types=1);

require_once __DIR__ . '/jobs.php';
require_once __DIR__ . '/server-config-api.php';

const RSM_CREDENTIALS_FILE =
    '/boot/config/plugins/remote.server.manager/secrets/credentials.conf';

const RSM_PINNED_KEY_PATTERN = '#^sha256//[A-Za-z0-9+/]{43}=$#D';

/**
 * Read the stored credentials with the same parser as the workers.
 * Returns null if there are none.
 */
function readKvmCredentials(string $path = RSM_CREDENTIALS_FILE): ?array
{
    clearstatcache(true, $path);

    if (!file_exists($path) && !is_link($path)) {
        return null;
    }

    $values = explode("\0", (string) shell_exec(
        '/bin/bash ' .
        escapeshellarg(__DIR__ . '/../scripts/read-credentials.sh') . ' ' .
        escapeshellarg($path) . ' 2>/dev/null'
    ));

    if (count($values) !== 5) {
        throw new RuntimeException('Invalid KVM credentials file');
    }

    return [
        'url' => $values[0],
        'user' => $values[1],
        'password' => $values[2],
        'pinned_key' => $values[3]
    ];
}

function formatKvmCredentials(array $settings): string
{
    $content = "# Written by Remote Server Manager\n" .
        'KVM_URL="' . $settings['url'] . "\"\n" .
        'KVM_USER="' . $settings['user'] . "\"\n" .
        'KVM_PASSWORD="' . $settings['password'] . "\"\n";

    if ($settings['pinned_key'] !== '') {
        $content .= 'KVM_PINNED_KEY="' . $settings['pinned_key'] . "\"\n";
    }

    return $content;
}

/**
 * Validate the submitted settings. An empty password stands for the
 * stored one, which is only used for the URL and user it belongs to.
 */
function kvmSettingsFromRequest(array $post): array
{
    $settings = [];

    foreach (['url', 'user', 'password', 'pinned_key'] as $key) {
        $value = $post[$key] ?? '';

        if (!is_string($value) ||
            strlen($value) > 1024 ||
            !preg_match('/^[^\x00-\x1F\x7F]*$/Du', $value)) {
            throw new InvalidArgumentException('Invalid KVM ' .
                str_replace('_', ' ', $key));
        }

        $settings[$key] = $value;
    }

    $settings['url'] = rtrim(trim($settings['url']), '/');

    if (!preg_match(
        '#^https://([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$#D',
        $settings['url']
    ) || !filter_var($settings['url'], FILTER_VALIDATE_URL)) {
        throw new InvalidArgumentException(
            'The KVM URL must look like https://192.168.1.50'
        );
    }

    if ($settings['user'] === '') {
        throw new InvalidArgumentException('Enter the KVM user');
    }

    if ($settings['pinned_key'] !== '' &&
        !preg_match(RSM_PINNED_KEY_PATTERN, $settings['pinned_key'])) {
        throw new InvalidArgumentException('Invalid KVM pinned key');
    }

    if ($settings['password'] === '') {
        try {
            $stored = readKvmCredentials();
        } catch (RuntimeException $e) {
            $stored = null;
        }

        if ($stored === null ||
            $stored['password'] === '' ||
            rtrim($stored['url'], '/') !== $settings['url'] ||
            $stored['user'] !== $settings['user']) {
            throw new InvalidArgumentException('Enter the KVM password');
        }

        $settings['password'] = $stored['password'];
    }

    return $settings;
}

/**
 * Read the certificate the KVM presents, without trusting it and
 * without sending any credentials.
 */
function readKvmCertificate(string $url): ?array
{
    $parts = parse_url($url);
    $host = $parts['host'] ?? '';

    $context = stream_context_create(['ssl' => [
        'verify_peer' => false,
        'verify_peer_name' => false,
        'capture_peer_cert' => true
    ]]);

    $socket = @stream_socket_client(
        'ssl://' . $host . ':' . ($parts['port'] ?? 443),
        $code,
        $message,
        5,
        STREAM_CLIENT_CONNECT,
        $context
    );

    if ($socket === false) {
        return null;
    }

    $certificate = stream_context_get_params($socket)
        ['options']['ssl']['peer_certificate'] ?? null;

    fclose($socket);

    if ($certificate === null) {
        return null;
    }

    $key = openssl_pkey_get_public($certificate);
    $details = $key === false ? false : openssl_pkey_get_details($key);
    $info = openssl_x509_parse($certificate);
    $fingerprint = openssl_x509_fingerprint($certificate, 'sha256');

    if ($details === false || $info === false || $fingerprint === false) {
        return null;
    }

    // curl hashes the DER form of the public key.
    $der = base64_decode(
        (string) preg_replace('/-----[^-]+-----|\s+/', '', $details['key'])
    );

    $name = $info['subject']['CN'] ?? '';

    return [
        'pinned_key' => 'sha256//' .
            base64_encode(hash('sha256', $der, true)),
        'fingerprint' => strtoupper(
            implode(':', str_split($fingerprint, 2))
        ),
        'name' => is_string($name) ? $name : '',
        'valid_to' => $info['validTo_time_t'] ?? null
    ];
}

function testKvmSettings(array $settings): array
{
    ensureRuntime();

    $file = tempnam(RSM_RUNTIME, '.kvm-credentials-');

    if ($file === false) {
        throw new RuntimeException('Unable to create temporary file');
    }

    $output = [];
    $exitCode = 0;

    try {
        if (dirname($file) !== RSM_RUNTIME ||
            !chmod($file, 0600) ||
            file_put_contents($file, formatKvmCredentials($settings)) === false) {
            throw new RuntimeException('Unable to write temporary file');
        }

        exec(
            '/usr/bin/timeout -k 15s 60s /bin/bash ' .
            escapeshellarg(__DIR__ . '/../scripts/kvm-test.sh') . ' ' .
            escapeshellarg($file) . ' 2>/dev/null',
            $output,
            $exitCode
        );
    } finally {
        @unlink($file);
    }

    if ($exitCode === 0) {
        $result = json_decode(implode("\n", $output), true);

        if (!is_array($result) || !is_array($result['ports'] ?? null)) {
            throw new RuntimeException('Invalid KVM test response');
        }

        return [
            'ok' => true,
            'connected' => true,
            'ports' => $result['ports']
        ];
    }

    $messages = [
        10 => 'KVM not reachable. Check the URL and the network.',
        11 => 'Unraid does not trust the certificate of the KVM.',
        12 => 'The certificate of the KVM is not the one trusted before.',
        13 => 'Login failed. Check user and password. ' .
            'Two-factor authentication must be off.',
        14 => 'Login succeeded, but the device reports no KVM ports. ' .
            'This model is not supported.',
        75 => 'The KVM is busy. Try again in a moment.'
    ];

    $response = [
        'ok' => true,
        'connected' => false,
        'message' => $messages[$exitCode] ?? 'KVM connection test failed'
    ];

    if ($exitCode === 11 || $exitCode === 12) {
        $response['certificate'] = readKvmCertificate($settings['url']);
        $response['certificate_changed'] = $exitCode === 12;
    }

    return $response;
}

function saveKvmSettings(
    array $settings,
    string $path = RSM_CREDENTIALS_FILE
): array {
    $directory = dirname($path);

    if (is_link($directory) ||
        (!is_dir($directory) && !mkdir($directory, 0700))) {
        throw new RuntimeException('Credentials directory unavailable');
    }

    if (is_link($path) || (file_exists($path) && !is_file($path))) {
        throw new RuntimeException('Invalid credentials file');
    }

    writeRegistryFile($path, formatKvmCredentials($settings));

    if (readKvmCredentials($path) !== $settings) {
        throw new RuntimeException('Credentials verification failed');
    }

    $output = [];
    $exitCode = 0;

    exec('sync -f -- ' . escapeshellarg($directory), $output, $exitCode);

    if ($exitCode !== 0) {
        throw new RuntimeException('Credentials could not be persisted');
    }

    // The next request logs in with the new credentials.
    foreach (glob(RSM_RUNTIME . '/kvm-session.*') ?: [] as $session) {
        @unlink($session);
    }

    return ['ok' => true, 'saved' => true];
}

function kvmSettingsGet(): never
{
    try {
        $stored = readKvmCredentials();
        $invalid = false;
    } catch (RuntimeException $e) {
        $stored = null;
        $invalid = true;
    }

    // The password itself never leaves the server.
    respond([
        'ok' => true,
        'invalid' => $invalid,
        'url' => $stored['url'] ?? '',
        'user' => $stored['user'] ?? '',
        'has_password' => ($stored['password'] ?? '') !== '',
        'pinned_key' => $stored['pinned_key'] ?? ''
    ]);
}

function kvmSettingsRespond(callable $callback, string $failure): never
{
    try {
        $response = $callback(kvmSettingsFromRequest($_POST));

    } catch (InvalidArgumentException $e) {
        respond(['ok' => false, 'error' => $e->getMessage()], 400);

    } catch (RegistryBlocked $e) {
        respond(['ok' => false, 'error' => $e->getMessage()], 409);

    } catch (Throwable $e) {
        error_log('Remote Server Manager: ' . $e->getMessage());
        respond(['ok' => false, 'error' => $failure], 503);
    }

    respond($response);
}

function kvmSettingsTest(): never
{
    kvmSettingsRespond(
        fn(array $settings) => testKvmSettings($settings),
        'Unable to test the KVM connection'
    );
}

function kvmSettingsSave(): never
{
    kvmSettingsRespond(
        fn(array $settings) => withRegistryLocks(
            fn() => saveKvmSettings($settings)
        ),
        'Unable to save the KVM connection'
    );
}

<?php

declare(strict_types=1);

require_once __DIR__ . '/../include/servers.php';

function validateRevisionMain(array $argv): int
{
    if (count($argv) !== 2 ||
        !preg_match('/^[a-f0-9]{64}$/D', $argv[1])) {
        fwrite(STDERR, "ERROR - Invalid revision\n");
        return 64;
    }

    try {
        $snapshot = loadServerRegistrySnapshot();
    } catch (Throwable $e) {
        fwrite(STDERR, "ERROR - Registry unavailable or invalid\n");
        return 69;
    }

    if (!hash_equals($snapshot['revision'], $argv[1])) {
        fwrite(STDERR, "ERROR - Configuration revision mismatch\n");
        return 79;
    }

    return 0;
}

if (PHP_SAPI !== 'cli') {
    http_response_code(403);
    exit;
}

exit(validateRevisionMain($argv));

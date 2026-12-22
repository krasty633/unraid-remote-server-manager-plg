<?php

declare(strict_types=1);

require_once __DIR__ . '/../include/servers.php';
require_once __DIR__ . '/../include/local-network.php';
require_once __DIR__ . '/../include/shutdown-profile.php';

if (PHP_SAPI !== 'cli') {
    http_response_code(403);
    exit(1);
}

try {
    if ($argc !== 2) {
        throw new RuntimeException('Invalid server ID');
    }

    echo json_encode(
        buildShutdownProfile(
            loadServerRegistry(),
            $argv[1],
            getLocalIPv4Addresses()
        ),
        JSON_THROW_ON_ERROR
    ) . PHP_EOL;

} catch (Throwable $e) {
    fwrite(STDERR, 'ERROR - ' . $e->getMessage() . PHP_EOL);
    exit(1);
}

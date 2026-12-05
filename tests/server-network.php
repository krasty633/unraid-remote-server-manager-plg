<?php

declare(strict_types=1);

$repo = dirname(__DIR__);

require_once $repo .
    '/source/usr/local/emhttp/plugins/remote.server.manager/include/network.php';

try {
    $registry = loadServerRegistry(
        $argv[1] ?? RSM_SERVER_CONFIG
    );

    $response = buildNetworkStatus($registry);

    echo "=== Server Network Status ===\n";

    foreach ($response['servers'] as $server) {
        printf(
            "%-20s %s\n",
            $server['id'],
            $server['network']
        );
    }

    echo "\n=== JSON Response ===\n";

    echo json_encode(
        $response,
        JSON_PRETTY_PRINT | JSON_THROW_ON_ERROR
    ) . "\n";

} catch (Throwable $e) {
    fwrite(STDERR, "ERROR - " . $e->getMessage() . "\n");
    exit(1);
}

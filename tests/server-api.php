<?php

declare(strict_types=1);

$repo = dirname(__DIR__);

require_once $repo .
    '/source/usr/local/emhttp/plugins/remote.server.manager/include/server-api.php';

try {
    $registry = loadServerRegistry(
        $repo . '/tests/fixtures/servers.json'
    );

    $response = buildServerList($registry);

    if ($response['ok'] !== true ||
        $response['count'] !== 3 ||
        count($response['servers']) !== 3) {
        throw new RuntimeException('Invalid server list response');
    }

    echo json_encode(
        $response,
        JSON_PRETTY_PRINT |
        JSON_UNESCAPED_SLASHES |
        JSON_THROW_ON_ERROR
    ) . "\n";

    echo "\nSUCCESS - Server List API functional test passed\n";

} catch (Throwable $e) {
    fwrite(STDERR, "ERROR - " . $e->getMessage() . "\n");
    exit(1);
}

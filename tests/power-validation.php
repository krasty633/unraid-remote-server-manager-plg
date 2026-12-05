<?php

declare(strict_types=1);

require_once __DIR__ .
    '/../source/usr/local/emhttp/plugins/remote.server.manager/include/status.php';

$passed = 0;
$failed = 0;

function testCase(
    string $name,
    string $power,
    string $network,
    bool $expectedStart,
    bool $expectedStop,
    bool $enabled = true,
    bool $busy = false,
    int $age = 0,
    bool $active = false,
    string $warning = '',
    string $jobStatus = 'completed',
    int $exitCode = 0
): void {
    global $passed, $failed;

    $job = [
        'action' => 'status',
        'status' => $jobStatus,
        'exit_code' => $exitCode,
        'started' => time() - $age
    ];

    $log = implode("\n", [
        'ATX Enabled: ' . ($enabled ? 'true' : 'false'),
        'ATX Busy: ' . ($busy ? 'true' : 'false'),
        "Power State: $power",
        "Network: $network",
        $warning
    ]);

    $result = parseServerStatus($job, $log, $active);

    $canStart = $result['can_start'] ?? false;
    $canStop = $result['can_stop'] ?? false;

    $ok = $canStart === $expectedStart &&
          $canStop === $expectedStop;

    printf(
        "%-35s %s\n",
        $name,
        $ok ? 'PASS' : 'FAIL'
    );

    if ($ok) {
        $passed++;
    } else {
        $failed++;
        echo json_encode($result, JSON_PRETTY_PRINT) . PHP_EOL;
    }
}

foreach ([
    '/mnt/cache/.kvm/unraid2-start.pending',
    '/mnt/cache/.kvm/unraid2-stop.pending'
] as $pending) {
    if (file_exists($pending)) {
        fwrite(STDERR, "Pending operation exists. Test aborted.\n");
        exit(2);
    }
}

testCase('Online server', 'on', 'ONLINE', false, true);
testCase('Offline server', 'off', 'OFFLINE', true, false);
testCase('On but unreachable', 'on', 'OFFLINE', false, false);
testCase('Off but reachable', 'off', 'ONLINE', false, false);

testCase('ATX disabled', 'off', 'OFFLINE', false, false,
    enabled: false);

testCase('ATX busy', 'on', 'ONLINE', false, false,
    busy: true);

testCase('Fresh status', 'on', 'ONLINE', false, true,
    age: 30);

testCase('Expired status', 'on', 'ONLINE', false, false,
    age: 61);

testCase('Future timestamp', 'on', 'ONLINE', false, false,
    age: -60);

testCase('Active worker', 'on', 'ONLINE', false, false,
    active: true);

testCase('Start pending', 'off', 'OFFLINE', false, false,
    warning: 'Previous start operation pending');

testCase('Shutdown pending', 'on', 'ONLINE', false, false,
    warning: 'Previous shutdown operation pending');

testCase('Failed status job', 'on', 'ONLINE', false, false,
    jobStatus: 'failed', exitCode: 1);

testCase('Interrupted status job', 'on', 'ONLINE', false, false,
    jobStatus: 'interrupted');

testCase('Non-zero exit code', 'on', 'ONLINE', false, false,
    exitCode: 1);

testCase('Invalid power state', 'unknown', 'ONLINE', false, false);

testCase('Invalid network state', 'on', 'UNKNOWN', false, false);

printf(
    "\nTotal: %d | Passed: %d | Failed: %d\n",
    $passed + $failed,
    $passed,
    $failed
);

exit($failed === 0 ? 0 : 1);

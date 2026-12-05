<?php

declare(strict_types=1);

const RSM_STATUS_MAX_AGE = 60;

function parseServerStatus(
    array $job,
    string $log,
    bool $active
): ?array {
    if (
        $active ||
        ($job['action'] ?? '') !== 'status' ||
        ($job['status'] ?? '') !== 'completed' ||
        ($job['exit_code'] ?? null) !== 0
    ) {
        return null;
    }

    $patterns = [
        'power'   => '/Power State:\s*(on|off)\s*$/m',
        'network' => '/Network:\s*(ONLINE|OFFLINE)\s*$/m',
        'enabled' => '/ATX Enabled:\s*(true|false)\s*$/m',
        'busy'    => '/ATX Busy:\s*(true|false)\s*$/m'
    ];

    $values = [];

    foreach ($patterns as $key => $pattern) {
        if (!preg_match($pattern, $log, $matches)) {
            return null;
        }

        $values[$key] = $matches[1];
    }

    $observedAt = (int) ($job['started'] ?? 0);
    $age = time() - $observedAt;

    $fresh = $observedAt > 0 &&
        $age >= 0 &&
        $age <= RSM_STATUS_MAX_AGE;

    $enabled = $values['enabled'] === 'true';
    $busy = $values['busy'] === 'true';

    $startPending = str_contains(
        $log,
        'Previous start operation pending'
    ) || file_exists(
        '/mnt/cache/.kvm/unraid2-start.pending'
    );

    $stopPending = str_contains(
        $log,
        'Previous shutdown operation pending'
    ) || file_exists(
        '/mnt/cache/.kvm/unraid2-stop.pending'
    );

    $safe = $fresh &&
        $enabled &&
        !$busy &&
        !$startPending &&
        !$stopPending;

    return [
        'power' => $values['power'],
        'network' => $values['network'],
        'atx_enabled' => $enabled,
        'atx_busy' => $busy,
        'start_pending' => $startPending,
        'stop_pending' => $stopPending,
        'observed_at' => $observedAt,
        'age_seconds' => $age,
        'fresh' => $fresh,
        'can_start' => $safe &&
            $values['power'] === 'off' &&
            $values['network'] === 'OFFLINE',
        'can_stop' => $safe &&
            $values['power'] === 'on' &&
            $values['network'] === 'ONLINE'
    ];
}

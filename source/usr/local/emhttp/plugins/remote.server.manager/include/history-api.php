<?php

declare(strict_types=1);

require_once __DIR__ . '/jobs.php';

/**
 * List the persistent power history without the logs, newest first.
 * Unreadable records are only counted.
 */
function historyList(): never
{
    $records = [];
    $unreadable = 0;

    foreach (persistentHistoryFiles() as $name => $file) {
        $history = readHistoryRecord($file);

        if ($history === null) {
            $unreadable++;
            continue;
        }

        $records[] = [
            'record' => $name,
            'action' => $history['job']['action'] ?? null,
            'server_id' => $history['job']['server_id'] ?? null,
            'status' => $history['job']['status'] ?? null,
            'started' => $history['job']['started'] ?? null,
            'duration_seconds' => $history['duration_seconds'] ?? null
        ];
    }

    respond([
        'ok' => true,
        'records' => $records,
        'unreadable' => $unreadable
    ]);
}

/**
 * Return the log of one record. Only names found in the history
 * directory are accepted, so no path can be injected.
 */
function historyLog(): never
{
    $name = $_POST['record'] ?? null;

    $file = is_string($name)
        ? (persistentHistoryFiles()[$name] ?? null)
        : null;

    $history = $file === null ? null : readHistoryRecord($file);

    if ($history === null) {
        respond([
            'ok' => false,
            'error' => 'History record not available'
        ], 404);
    }

    respond([
        'ok' => true,
        'record' => $name,
        'log' => $history['log'],
        'log_truncated' => ($history['log_truncated'] ?? false) === true
    ]);
}

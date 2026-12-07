<?php

declare(strict_types=1);

require_once __DIR__ . '/../include/settings.php';

if (PHP_SAPI !== 'cli' || $argc !== 1) {
    exit(64);
}

exit(readPowerSetting() ? 0 : 77);

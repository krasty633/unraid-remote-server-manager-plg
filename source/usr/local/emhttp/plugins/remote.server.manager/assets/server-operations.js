(function ($) {
    'use strict';

    const endpoint =
        '/plugins/remote.server.manager/include/backend.php';

    let requesting = false;
    let statusRequest = null;
    let submitting = false;
    let active = true;
    let powerEnabled = false;
    let persistentState = 'unknown';
    let runtimeState = 'unknown';
    let powerPending = true;
    let pendingOperation = null;
    let lastCompletedJob = null;
    let statusObservedAt = 0;
    let requestedShutdown = null;

    function request(data) {
        return $.ajax({
            url: endpoint,
            method: 'POST',
            dataType: 'json',
            timeout: 15000,
            data: data
        });
    }

    function setLog(selector, value) {
        const element = $(selector);
        const log = typeof value === 'string' ? value : '';

        if (element.text() !== log) {
            element.text(log);
            element.scrollTop(element.prop('scrollHeight'));
        }
    }

    function formatDuration(seconds) {
        if (!Number.isFinite(seconds)) {
            return '--';
        }

        seconds = Math.max(0, Math.floor(seconds));

        return [
            Math.floor(seconds / 3600),
            Math.floor(seconds % 3600 / 60),
            seconds % 60
        ].map(value =>
            String(value).padStart(2, '0')
        ).join(':');
    }

    function isBusy() {
        return submitting || active;
    }

    function hasFreshStatus() {
        return statusObservedAt > 0 &&
            Date.now() - statusObservedAt <= 10000;
    }

    function canSwitchKvm() {
        return !isBusy() &&
            hasFreshStatus() &&
            !powerPending &&
            !window.rsmKvmSwitch.isBusy() &&
            !window.rsmServerOverview.isBusy();
    }

    // The blocker functions return why an action is not possible, or
    // null. Background checks do not count: the backend waits for
    // them, so they must not discard an answer the user has given.
    function operationBlocker() {
        if (submitting) {
            return 'Another request is being sent.';
        }

        if (statusObservedAt === 0) {
            return 'The operation status is unavailable.';
        }

        if (active) {
            return 'Another operation is running.';
        }

        if (!hasFreshStatus()) {
            return 'The operation status is out of date.';
        }

        if (window.rsmKvmSwitch.isBusy()) {
            return 'The KVM port is being switched.';
        }

        return null;
    }

    function startBlocker(card, revision) {
        const reason = operationBlocker();

        if (reason) {
            return reason;
        }

        if (powerPending) {
            return 'An earlier start is still unconfirmed.';
        }

        if (!powerEnabled) {
            return 'Power management is not enabled.';
        }

        if (!card.length) {
            return 'The server overview is being reloaded.';
        }

        if (!/^[a-f0-9]{64}$/.test(revision || '') ||
            card.attr('data-revision') !== revision) {
            return 'The server configuration changed.';
        }

        const network = card.find('.rsm-network-status strong').text();

        if (network === 'ONLINE') {
            return 'The server is already online.';
        }

        if (network !== 'UNREACHABLE') {
            return 'The network status of the server is not known.';
        }

        if (Date.now() - Number(
            card.attr('data-network-observed-at') || 0
        ) > 45000) {
            return 'The network status of the server is out of date.';
        }

        if (card.find('.rsm-kvm-power strong').text() === 'ON') {
            return 'The server is already powered on.';
        }

        if (card.find('.rsm-kvm-selection strong').text() ===
            'PORT MISMATCH') {
            return 'The KVM port does not match the configuration.';
        }

        return null;
    }

    function pendingBlocker() {
        const reason = operationBlocker();

        if (reason) {
            return reason;
        }

        return powerPending && pendingOperation?.resolvable === true
            ? null
            : 'There is no unconfirmed start to resolve.';
    }

    function canResolvePending() {
        return !requesting &&
            !window.rsmServerOverview.isBusy() &&
            pendingBlocker() === null;
    }

    function reportBlocked(reason) {
        window.rsmDialog.alert('Nothing was sent. ' + reason);
    }

    // A status response from before the request would show the old
    // state as current, so a running status request is dropped.
    function beginSubmit() {
        statusRequest?.abort();

        submitting = true;
        updateButtons();
    }

    function describePending() {
        if (!pendingOperation) {
            return 'BLOCKED';
        }

        if (pendingOperation.resolvable !== true) {
            return 'BLOCKED - invalid state file, remove it over SSH';
        }

        const server = pendingOperation.server_id || 'unknown server';
        const started = Number.isFinite(pendingOperation.started_at)
            ? new Date(pendingOperation.started_at * 1000)
                .toLocaleString()
            : 'unknown time';

        return 'BLOCKED - unconfirmed start of ' + server +
            ' (' + started + ')';
    }

    function powerSettingBlocker(enabled) {
        const reason = operationBlocker();

        if (reason) {
            return reason;
        }

        if (powerPending) {
            return 'An earlier start is still unconfirmed.';
        }

        if (!window.rsmServerConfig ||
            window.rsmServerConfig.isBusy()) {
            return 'The server configuration is being edited.';
        }

        if (['unknown', 'unavailable'].includes(persistentState) ||
            runtimeState === 'unknown') {
            return 'The saved setting is not available.';
        }

        if (enabled
            ? powerEnabled
            : persistentState === 'disabled' &&
                runtimeState === 'absent') {
            return 'Power management is already ' +
                (enabled ? 'enabled.' : 'disabled.');
        }

        return null;
    }

    function canChangePowerSetting(enabled) {
        return !requesting &&
            !window.rsmServerOverview.isBusy() &&
            powerSettingBlocker(enabled) === null;
    }

    const PERSISTENT_LABELS = {
        enabled: 'Enabled',
        disabled: 'Disabled',
        missing: 'Not configured',
        invalid: 'Invalid settings file',
        unavailable: 'Flash drive unavailable',
        unknown: 'Unknown'
    };

    const RUNTIME_LABELS = {
        present: 'Yes',
        absent: 'No',
        invalid: 'Invalid state, disable and enable again',
        unknown: 'Unknown'
    };

    function renderPowerState() {
        let status = 'OUT OF SYNC';

        if (persistentState === 'unknown' ||
            runtimeState === 'unknown') {
            status = 'UNKNOWN';
        } else if (persistentState === 'unavailable') {
            status = 'STORAGE UNAVAILABLE';
        } else if (persistentState === 'invalid') {
            status = 'INVALID SETTINGS';
        } else if (runtimeState === 'invalid') {
            status = 'INVALID RUNTIME STATE';
        } else if (powerEnabled) {
            status = 'ENABLED';
        } else if (persistentState === 'disabled' &&
                   runtimeState === 'absent') {
            status = 'DISABLED';
        } else if (persistentState === 'missing' &&
                   runtimeState === 'absent') {
            status = 'NOT CONFIGURED';
        }

        $('#rsm-power-enabled').text(status);
        $('#rsm-power-persistent').text(
            PERSISTENT_LABELS[persistentState] || 'Unknown'
        );
        $('#rsm-power-runtime').text(
            RUNTIME_LABELS[runtimeState] || 'Unknown'
        );
    }

    function updateButtons() {
        $('#rsm-power-enable')
            .prop('disabled', !canChangePowerSetting(true));

        $('#rsm-power-disable')
            .prop('disabled', !canChangePowerSetting(false));

        $('#rsm-pending-resolve')
            .prop('hidden', !(
                powerPending &&
                !active &&
                pendingOperation !== null &&
                pendingOperation.resolvable === true
            ))
            .prop('disabled', !canResolvePending());

        const blocked =
            isBusy() ||
            !powerEnabled ||
            powerPending ||
            !hasFreshStatus() ||
            window.rsmKvmSwitch.isBusy() ||
            window.rsmServerOverview.isBusy();

        $('.rsm-shutdown-button').each(function () {
            const button = $(this);
            const card = button.closest('.rsm-overview-card');

            button.prop('disabled',
                blocked ||
                !/^[a-f0-9]{64}$/.test(
                    card.attr('data-revision') || ''
                ) ||
                button.attr('data-eligible') !== 'true' ||
                card.find('.rsm-network-status strong').text() !==
                    'ONLINE' ||
                Date.now() - Number(
                    card.attr('data-network-observed-at') || 0
                ) > 45000
            );
        });

        $('.rsm-start-button').each(function () {
            const button = $(this);
            const card = button.closest('.rsm-overview-card');

            button.prop('disabled',
                window.rsmServerOverview.isBusy() ||
                button.attr('data-eligible') !== 'true' ||
                startBlocker(card, card.attr('data-revision')) !== null
            );
        });

        $('.rsm-kvm-button').each(function () {
            $(this).prop('disabled',
                !canSwitchKvm() ||
                !/^[a-f0-9]{64}$/.test(
                    $(this).closest('.rsm-overview-card')
                        .attr('data-revision') || ''
                ) ||
                $(this).attr('data-enabled') !== 'true'
            );
        });
    }

    function render(data) {
        const job = data.job || {};
        const history = data.last_power;
        const previous = history?.job;

        active = data.active !== false;
        persistentState = [
            'enabled', 'disabled', 'missing',
            'invalid', 'unavailable'
        ].includes(data.power_persistent_state)
            ? data.power_persistent_state
            : 'unknown';

        runtimeState = [
            'present', 'absent', 'invalid'
        ].includes(data.power_runtime_state)
            ? data.power_runtime_state
            : 'unknown';

        powerEnabled =
            data.power_enabled === true &&
            persistentState === 'enabled' &&
            runtimeState === 'present';
        powerPending = data.power_pending !== false;
        pendingOperation =
            powerPending &&
            data.pending_operation !== null &&
            typeof data.pending_operation === 'object'
                ? data.pending_operation
                : null;
        statusObservedAt = Date.now();

        renderPowerState();

        $('#rsm-pending').text(
            powerPending
                ? (active && job.action === 'server_start' &&
                    job.status === 'running'
                    ? 'IN PROGRESS'
                    : describePending())
                : 'None'
        );

        $('#rsm-operation').text(
            active
                ? (job.action === 'server_start'
                    ? 'STARTING ' + job.server_id
                    : job.action === 'server_shutdown'
                        ? 'SHUTTING DOWN ' + job.server_id
                        : 'BUSY')
                : 'IDLE'
        );

        $('#rsm-result').text(
            (job.status || 'unknown').toUpperCase()
        );

        $('#rsm-elapsed').text(
            Number.isFinite(job.started)
                ? formatDuration(
                    (job.finished || data.timestamp) - job.started
                )
                : '--'
        );

        setLog('#rsm-log', data.log);

        $('#rsm-last-server').text(
            previous?.server_id ||
            (previous ? 'Unknown' : '--')
        );

        $('#rsm-last-action').text(
            !previous
                ? '--'
                : previous.action === 'server_shutdown'
                    ? 'SHUTDOWN' : 'START'
        );

        $('#rsm-last-result').text(
            previous?.status?.toUpperCase() || '--'
        );

        $('#rsm-last-duration').text(
            formatDuration(history?.duration_seconds)
        );

        setLog(
            '#rsm-power-log',
            history?.log || 'No power operation recorded.'
        );

        if (!active &&
            ['server_start', 'server_shutdown'].includes(job.action) &&
            job.id !== lastCompletedJob) {

            lastCompletedJob = job.id;

            $('.rsm-start-button').prop('disabled', true);
            $('.rsm-shutdown-button').prop('disabled', true);

            $('#rsm-overview-refresh').trigger('click');
            window.rsmPowerHistory?.refresh();

            if (job.id === requestedShutdown &&
                job.status !== 'completed') {
                window.rsmDialog.alert(
                    'The shutdown of ' + job.server_id +
                    ' is not confirmed. Nothing was forced. ' +
                    'See the operation log and check the server.'
                );
            }
        }

        updateButtons();
    }

    function pollJob() {
        if (requesting || submitting ||
            window.rsmKvmSwitch.isBusy()) {
            return;
        }

        requesting = true;

        statusRequest = request({
            action: 'job_status'
        }).done(function (data) {
            if (data.ok === true) {
                render(data);
            } else {
                invalidateStatus();
            }
        }).fail(invalidateStatus)
          .always(function () {
              requesting = false;
              statusRequest = null;
              updateButtons();
          });
    }

    function invalidateStatus() {
        active = true;
        powerEnabled = false;
        persistentState = 'unknown';
        runtimeState = 'unknown';
        powerPending = true;
        pendingOperation = null;
        statusObservedAt = 0;

        $('#rsm-operation').text('STATUS UNAVAILABLE');
        renderPowerState();
        $('#rsm-pending').text('UNKNOWN');

        updateButtons();
    }

    $(document).on('click', '.rsm-start-button', function () {
        updateButtons();

        if (this.disabled || submitting) {
            return;
        }

        const serverId = $(this).attr('data-server-id');
        const serverName = $(this).attr('data-server-name');
        const revision = $(this)
            .closest('.rsm-overview-card')
            .attr('data-revision');

        if (!/^[a-f0-9]{64}$/.test(revision || '')) {
            return;
        }

        if (!serverId ||
            !/^[a-z0-9][a-z0-9_-]{0,63}$/.test(serverId)) {
            return;
        }

        window.rsmDialog.confirm('Start ' + serverName + '?', function () {
            // The overview may have been rebuilt since the click.
            const reason = startBlocker(
                $('.rsm-overview-card[data-server-id="' +
                    serverId + '"]'),
                revision
            );

            if (reason) {
                reportBlocked(reason);
                return;
            }

            beginSubmit();

            $('#rsm-operation').text('REQUESTING ' + serverName);

            request({
                action: 'job_start',
                operation: 'server_start',
                server_id: serverId,
                revision: revision
            }).done(function (data) {
                invalidateStatus();

                if (data.ok === true && data.job_id) {
                    $('#rsm-operation').text('START REQUESTED');
                } else {
                    window.rsmDialog.alert('Job reservation not confirmed');
                }
            }).fail(function (xhr) {
                invalidateStatus();

                if (xhr.status === 409) {
                    $('.rsm-overview-card')
                        .removeAttr('data-revision');

                    updateButtons();
                    $('#rsm-overview-refresh').trigger('click');
                }

                window.rsmDialog.alert(
                    xhr.responseJSON?.error ||
                    'Start request uncertain. Check operation status.'
                );
            }).always(function () {
                submitting = false;
                pollJob();
            });
        });
    });

    function shutdownMessage(name, mounts) {
        let message = 'Shut down ' + name + '?\n\n' +
            'All services, containers and virtual machines on it stop.';

        if (mounts.length > 0) {
            message += '\n\nWARNING: This Unraid host still uses shares ' +
                'of ' + name + ':\n' + mounts.join('\n') + '\n' +
                'Unmount them first, or access to them may hang.';
        }

        return message +
            '\n\nType y to shut down or N to cancel (case-sensitive).';
    }

    function submitShutdown(id, name, revision) {
        beginSubmit();

        $('#rsm-operation').text('REQUESTING SHUTDOWN ' + name);

        request({
            action: 'job_start',
            operation: 'server_shutdown',
            server_id: id,
            revision: revision,
            confirmation: 'y'
        }).done(function (data) {
            invalidateStatus();

            if (data.ok === true && data.job_id) {
                requestedShutdown = data.job_id;
                $('#rsm-operation').text('SHUTDOWN REQUESTED');
            } else {
                window.rsmDialog.alert('Job reservation not confirmed');
            }
        }).fail(function (xhr) {
            invalidateStatus();

            if (xhr.status === 409) {
                $('#rsm-overview-refresh').trigger('click');
            }

            window.rsmDialog.alert(
                xhr.responseJSON?.error ||
                'Shutdown request uncertain. Check operation status.'
            );
        }).always(function () {
            submitting = false;
            pollJob();
        });
    }

    $(document).on('click', '.rsm-shutdown-button', function () {
        updateButtons();

        if (this.disabled || submitting) {
            return;
        }

        const id = $(this).attr('data-server-id');
        const name = $(this).attr('data-server-name');
        const revision = $(this)
            .closest('.rsm-overview-card')
            .attr('data-revision');

        submitting = true;
        updateButtons();

        request({
            action: 'shutdown_precheck',
            server_id: id
        }).done(function (data) {
            if (data.ok !== true || !Array.isArray(data.mounts)) {
                window.rsmDialog.alert('Invalid shutdown check response');
                return;
            }

            if (data.ready !== true) {
                window.rsmDialog.alert(
                    'SSH access to ' + name + ' is not set up. ' +
                    'Open Shutdown Setup first.'
                );
                return;
            }

            // The launcher checks the revision, power management and
            // locks again, so a change while typing is caught there.
            window.rsmDialog.confirmTyped(
                shutdownMessage(name, data.mounts),
                function () {
                    const reason = operationBlocker();

                    if (reason) {
                        reportBlocked(reason);
                        return;
                    }

                    submitShutdown(id, name, revision);
                },
                'Shut down ' + name
            );
        }).fail(function (xhr) {
            window.rsmDialog.alert(
                xhr.responseJSON?.error || 'Shutdown check failed'
            );
        }).always(function () {
            submitting = false;
            updateButtons();
        });
    });

    $(document).on(
        'click',
        '#rsm-power-enable, #rsm-power-disable',
        function () {
        const enabled = this.id === 'rsm-power-enable';

        updateButtons();

        if (this.disabled || !canChangePowerSetting(enabled)) {
            return;
        }

        const message = enabled
            ? 'Enable persistent power management? This setting survives reboots.'
            : 'Disable persistent power management?';

        window.rsmDialog.confirm(message, function () {
            const reason = powerSettingBlocker(enabled);

            if (reason) {
                reportBlocked(reason);
                return;
            }

            beginSubmit();

            request({
                action: 'power_settings_save',
                power_enabled: enabled ? '1' : '0'
            }).done(function (data) {
                invalidateStatus();

                if (data.ok !== true ||
                    data.persistent !== true ||
                    data.power_enabled !== enabled) {
                    window.rsmDialog.alert('Power settings update not confirmed.');
                }
            }).fail(function (xhr) {
                invalidateStatus();

                window.rsmDialog.alert(
                    xhr.responseJSON?.error ||
                    'Power settings update uncertain. Check status before rebooting.'
                );
            }).always(function () {
                submitting = false;
                pollJob();
            });
        });
    });

    $(document).on('click', '#rsm-pending-resolve', function () {
        updateButtons();

        if (this.disabled || !canResolvePending()) {
            return;
        }

        const expected = pendingOperation.started_at;

        const message =
            describePending().replace(/^BLOCKED - /, '') + '.\n\n' +
            'Check the server first: is it running, or is it still off?\n' +
            'Marking the operation as resolved sends no power command. ' +
            'It only unblocks starting, KVM switching and configuration changes.\n\n' +
            'Mark as resolved?';

        window.rsmDialog.confirm(message, function () {
            const reason = pendingBlocker();

            if (reason) {
                reportBlocked(reason);
                return;
            }

            beginSubmit();

            request({
                action: 'pending_resolve',
                started_at: Number.isFinite(expected) ? String(expected) : ''
            }).done(function (data) {
                invalidateStatus();

                if (data.ok !== true || data.resolved !== true) {
                    window.rsmDialog.alert('Resolution not confirmed. Check status.');
                }
            }).fail(function (xhr) {
                invalidateStatus();

                window.rsmDialog.alert(
                    xhr.responseJSON?.error ||
                    'Resolution uncertain. Check status.'
                );
            }).always(function () {
                submitting = false;
                pollJob();
            });
        });
    });

    window.rsmOperations = {
        isBusy: isBusy,
        canSwitchKvm: canSwitchKvm,
        refreshStatus: function () {
            invalidateStatus();
            pollJob();
        },
        updateButtons: updateButtons
    };

    $(function () {
        pollJob();

        setInterval(pollJob, 2000);
        setInterval(updateButtons, 1000);
    });

})(jQuery);

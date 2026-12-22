(function ($) {
    'use strict';

    const endpoint =
        '/plugins/remote.server.manager/include/backend.php';

    // Newest records that stay visible while the list is collapsed.
    const COLLAPSED_ROWS = 5;

    let records = [];
    let expanded = false;
    let latestList = 0;
    let latestLog = 0;

    function request(data) {
        return $.ajax({
            url: endpoint,
            method: 'POST',
            dataType: 'json',
            timeout: 15000,
            data: data
        });
    }

    function formatDuration(seconds) {
        if (!Number.isFinite(seconds) || seconds < 0) {
            return '--';
        }

        return [
            Math.floor(seconds / 3600),
            Math.floor(seconds % 3600 / 60),
            Math.floor(seconds % 60)
        ].map(value =>
            String(value).padStart(2, '0')
        ).join(':');
    }

    const ACTIONS = {
        server_start: 'START',
        server_shutdown: 'SHUTDOWN'
    };

    function describe(record) {
        return {
            date: Number.isFinite(record.started)
                ? new Date(record.started * 1000).toLocaleString()
                : '--',
            server: String(record.server_id || 'Unknown'),
            action: ACTIONS[record.action] || '--',
            result: String(record.status || 'unknown').toUpperCase(),
            duration: formatDuration(record.duration_seconds)
        };
    }

    function row(record) {
        const text = describe(record);

        return $('<tr>').append(
            $('<td>').text(text.date),
            $('<td>').text(text.server),
            $('<td>').text(text.action),
            $('<td>').text(text.result),
            $('<td>').text(text.duration),
            $('<td>').append(
                $('<button>')
                    .attr('type', 'button')
                    .text('Show')
                    .on('click', function () {
                        showLog(
                            record.record,
                            text.server + ' - ' + text.date
                        );
                    })
            )
        );
    }

    function renderRecords() {
        const visible = expanded
            ? records
            : records.slice(0, COLLAPSED_ROWS);

        $('#rsm-history-records').empty().append(visible.map(row));

        $('#rsm-history-toggle')
            .text(expanded ? 'Show less' : 'Show all (' + records.length + ')')
            .attr('aria-expanded', String(expanded))
            .prop('hidden', records.length <= COLLAPSED_ROWS);
    }

    function scrollToElement(selector) {
        $(selector)[0]?.scrollIntoView({ block: 'nearest' });
    }

    function render(data) {
        records = data.records;
        renderRecords();

        const notes = [];

        if (data.records.length === 0) {
            notes.push('No power operation recorded.');
        }

        if (data.unreadable > 0) {
            notes.push(data.unreadable + ' unreadable record(s) skipped.');
        }

        $('#rsm-history-status').text(notes.join(' '));
    }

    function refresh() {
        const current = ++latestList;

        request({ action: 'history_list' }).done(function (data) {
            if (current !== latestList) {
                return;
            }

            if (data.ok === true && Array.isArray(data.records)) {
                render(data);
            } else {
                $('#rsm-history-status').text('Power history unavailable.');
            }
        }).fail(function () {
            if (current === latestList) {
                $('#rsm-history-status').text('Power history unavailable.');
            }
        });
    }

    function showLog(name, title) {
        const current = ++latestLog;

        function show(log) {
            if (current === latestLog) {
                $('#rsm-history-log').text(log);
                scrollToElement('#rsm-history-details');
            }
        }

        $('#rsm-history-title').text('Log: ' + title);
        $('#rsm-history-details').prop('hidden', false);
        show('Loading...');

        request({
            action: 'history_log',
            record: name
        }).done(function (data) {
            if (data.ok !== true || typeof data.log !== 'string') {
                show('Log not available.');
                return;
            }

            show(
                (data.log_truncated ? '[Beginning of log removed]\n' : '') +
                data.log
            );
        }).fail(function (xhr) {
            show(xhr.responseJSON?.error || 'Log not available.');
        });
    }

    window.rsmPowerHistory = { refresh: refresh };

    $(function () {
        $('#rsm-history-toggle').on('click', function () {
            expanded = !expanded;
            renderRecords();
            scrollToElement('#rsm-history-toggle');
        });

        refresh();
    });

})(jQuery);

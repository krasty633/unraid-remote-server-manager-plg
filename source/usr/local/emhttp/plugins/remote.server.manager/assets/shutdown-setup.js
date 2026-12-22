(function ($) {
    'use strict';

    const endpoint =
        '/plugins/remote.server.manager/include/backend.php';

    let busy = false;

    function request(data) {
        return $.ajax({
            url: endpoint,
            method: 'POST',
            dataType: 'json',
            timeout: 120000,
            data: data
        });
    }

    function setStatus(message, type) {
        $('#rsm-shutdown-setup-status')
            .removeClass('rsm-config-error rsm-config-success')
            .addClass(type ? 'rsm-config-' + type : '')
            .text(message);
    }

    function setBusy(value) {
        busy = value;
        $('#rsm-shutdown-setup-panel button').prop('disabled', value);
    }

    function fail(xhr) {
        setBusy(false);
        setStatus(
            xhr.responseJSON?.error || 'Request failed. Try again.',
            'error'
        );
    }

    // The clipboard API exists only over HTTPS. The WebGUI is often
    // opened over HTTP, where copying the selected text still works.
    function copySelected(field) {
        field.focus();
        field.select();

        try {
            return document.execCommand('copy');
        } catch (e) {
            return false;
        }
    }

    function showCopied(copied) {
        setStatus(
            copied
                ? 'Command copied'
                : 'Copying was blocked by the browser. ' +
                    'The command is selected, press Ctrl+C.',
            copied ? 'success' : 'error'
        );
    }

    function copyCommand() {
        const field = $('#rsm-shutdown-command')[0];

        if (!field.value) {
            return;
        }

        if (!navigator.clipboard || !window.isSecureContext) {
            showCopied(copySelected(field));
            return;
        }

        navigator.clipboard.writeText(field.value).then(
            () => showCopied(true),
            () => showCopied(copySelected(field))
        );
    }

    function askForHostKey(name, data, onAccept) {
        window.rsmDialog.confirm(
            (data.changed
                ? 'WARNING: ' + name + ' presents a different host key ' +
                    'than before. Continue only if you know why.\n\n'
                : '') +
            'Host key of ' + name + ':\n' + data.fingerprint + '\n\n' +
            'Compare it with the last line the command printed on the ' +
            'server. Is it the same?',
            onAccept,
            'SSH host key'
        );
    }

    // The host key is confirmed once; the login is only tried after it.
    function test(id, name, fingerprint) {
        if (busy) {
            return;
        }

        setBusy(true);
        setStatus('Testing ' + name + '...');

        request({
            action: 'shutdown_setup_test',
            server_id: id,
            fingerprint: fingerprint
        }).done(function (data) {
            setBusy(false);

            if (data.state === 'ready') {
                setStatus(name + ' is ready for remote shutdown', 'success');
            } else if (data.state === 'confirm') {
                setStatus('Host key of ' + name + ' not confirmed', 'error');
                askForHostKey(name, data, function () {
                    test(id, name, data.fingerprint);
                });
            } else {
                setStatus(
                    name + ': ' + (data.message || 'Invalid test response'),
                    'error'
                );
            }
        }).fail(fail);
    }

    function showServers() {
        const list = $('#rsm-shutdown-servers').empty();
        const buttons = $('.rsm-shutdown-button[data-eligible="true"]');

        buttons.each(function () {
            const id = $(this).attr('data-server-id');
            const name = $(this).attr('data-server-name');

            $('<button>')
                .attr('type', 'button')
                .text('Test ' + name)
                .on('click', function () {
                    test(id, name, '');
                })
                .appendTo(list);
        });

        if (buttons.length === 0) {
            list.text(
                'No server yet. Enable Remote Shutdown for a server ' +
                'under Configure Servers first.'
            );
        }
    }

    function open() {
        if (busy) {
            return;
        }

        $('#rsm-shutdown-setup-panel').prop('hidden', false);
        $('#rsm-shutdown-command').val('');
        showServers();
        setBusy(true);
        setStatus('Loading...');

        request({ action: 'shutdown_setup_get' }).done(function (data) {
            setBusy(false);
            $('#rsm-shutdown-command').val(data.command);
            setStatus('');
        }).fail(fail);
    }

    $(function () {
        $('#rsm-shutdown-setup-open').on('click', open);

        $('#rsm-shutdown-copy').on('click', copyCommand);

        $('#rsm-shutdown-command').on('focus', function () {
            this.select();
        });

        $('#rsm-shutdown-setup-close').on('click', function () {
            $('#rsm-shutdown-setup-panel').prop('hidden', true);
        });
    });

})(jQuery);

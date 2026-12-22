(function ($) {
    'use strict';

    const endpoint =
        '/plugins/remote.server.manager/include/backend.php';

    let busy = false;
    let pinnedKey = '';
    let storedPassword = false;

    function request(data) {
        return $.ajax({
            url: endpoint,
            method: 'POST',
            dataType: 'json',
            timeout: 90000,
            data: data
        });
    }

    function setStatus(message, type) {
        $('#rsm-kvm-settings-status')
            .removeClass('rsm-config-error rsm-config-success')
            .addClass(type ? 'rsm-config-' + type : '')
            .text(message);
    }

    function setBusy(value) {
        busy = value;

        [
            '#rsm-kvm-url', '#rsm-kvm-user', '#rsm-kvm-password',
            '#rsm-kvm-test', '#rsm-kvm-save', '#rsm-kvm-cancel',
            '#rsm-kvm-unpin'
        ].forEach(function (selector) {
            $(selector).prop('disabled', value);
        });
    }

    function setPinnedKey(value) {
        pinnedKey = value;

        $('#rsm-kvm-certificate').text(
            value
                ? 'only this key is accepted (' + value + ')'
                : 'must be trusted by Unraid'
        );
        $('#rsm-kvm-unpin').prop('hidden', !value);
    }

    function showPorts(ports) {
        const list = $('#rsm-kvm-ports').empty();

        ports.forEach(function (port) {
            list.append(
                $('<div>').text(
                    'KVM Port ID ' + port.id +
                    ' | KVM Port Index ' + port.index +
                    (port.name ? ' | ' + port.name : '') +
                    (port.video_connected ? ' | Video connected' : '')
                )
            );
        });
    }

    function values(action) {
        return {
            action: action,
            url: $('#rsm-kvm-url').val(),
            user: $('#rsm-kvm-user').val(),
            password: $('#rsm-kvm-password').val(),
            pinned_key: pinnedKey
        };
    }

    function fail(xhr) {
        setBusy(false);
        setStatus(
            xhr.responseJSON && xhr.responseJSON.error
                ? xhr.responseJSON.error
                : 'Request failed. Try again.',
            'error'
        );
    }

    function askForCertificate(data, onAccept) {
        const certificate = data.certificate;

        window.rsmDialog.confirm(
            (data.certificate_changed
                ? 'WARNING: The KVM presents a different certificate ' +
                    'than before. Continue only if you know why.\n\n'
                : 'Unraid does not trust the certificate of the KVM. ' +
                    'This is normal for a self-signed certificate.\n\n') +
            'Name: ' + (certificate.name || '--') + '\n' +
            'Valid until: ' + (certificate.valid_to
                ? new Date(certificate.valid_to * 1000).toLocaleDateString()
                : '--') + '\n' +
            'SHA-256 fingerprint:\n' + certificate.fingerprint + '\n\n' +
            'Compare the fingerprint with the certificate your browser ' +
            'shows for the KVM. Trust this certificate?',
            onAccept,
            'KVM certificate'
        );
    }

    // Calls onResult(data) after a test. An untrusted certificate is
    // shown first; the password is only sent once it is accepted.
    function test(onResult) {
        setBusy(true);
        setStatus('Testing connection...');
        showPorts([]);

        request(values('kvm_settings_test')).done(function (data) {
            setBusy(false);

            if (data.ok !== true) {
                setStatus('Invalid test response', 'error');
                return;
            }

            if (data.connected) {
                setStatus('Connection successful', 'success');
                showPorts(data.ports);
                onResult(data);
                return;
            }

            setStatus(data.message, 'error');

            if (data.certificate) {
                askForCertificate(data, function () {
                    setPinnedKey(data.certificate.pinned_key);
                    test(onResult);
                });
                return;
            }

            onResult(data);
        }).fail(fail);
    }

    function save() {
        setBusy(true);
        setStatus('Saving...');

        request(values('kvm_settings_save')).done(function (data) {
            setBusy(false);

            if (data.ok !== true) {
                setStatus('Invalid save response', 'error');
                return;
            }

            storedPassword = true;
            showPasswordHint();
            setStatus('Saved', 'success');
            $('#rsm-overview-refresh').trigger('click');
        }).fail(fail);
    }

    function testAndSave() {
        test(function (data) {
            if (data.connected) {
                save();
                return;
            }

            window.rsmDialog.confirm(
                data.message + '\n\nSave anyway?',
                save
            );
        });
    }

    function showPasswordHint() {
        $('#rsm-kvm-password').val('').attr(
            'placeholder',
            storedPassword ? 'Leave empty to keep the saved password' : ''
        );
    }

    function open() {
        if (busy) {
            return;
        }

        $('#rsm-kvm-settings-panel').prop('hidden', false);
        setBusy(true);
        setStatus('Loading...');
        showPorts([]);

        request({ action: 'kvm_settings_get' }).done(function (data) {
            setBusy(false);

            $('#rsm-kvm-url').val(data.url);
            $('#rsm-kvm-user').val(data.user || 'admin');
            storedPassword = data.has_password === true;
            showPasswordHint();
            setPinnedKey(data.pinned_key);

            setStatus(
                data.invalid
                    ? 'The saved credentials are not readable. Enter them again.'
                    : '',
                data.invalid ? 'error' : undefined
            );
        }).fail(fail);
    }

    function close() {
        $('#rsm-kvm-password').val('');
        $('#rsm-kvm-settings-panel').prop('hidden', true);
    }

    $(function () {
        $('#rsm-kvm-settings-open').on('click', open);
        $('#rsm-kvm-cancel').on('click', close);
        $('#rsm-kvm-test').on('click', function () {
            test(function () {});
        });
        $('#rsm-kvm-unpin').on('click', function () {
            setPinnedKey('');
        });

        // A pinned key belongs to one device.
        $('#rsm-kvm-url').on('input', function () {
            setPinnedKey('');
        });

        $('#rsm-kvm-settings-panel').on('submit', function (event) {
            event.preventDefault();

            if (!busy) {
                testAndSave();
            }
        });
    });

})(jQuery);

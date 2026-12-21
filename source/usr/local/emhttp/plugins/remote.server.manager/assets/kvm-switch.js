(function ($) {
    'use strict';

    const endpoint =
        '/plugins/remote.server.manager/include/backend.php';

    let switching = false;

    function setBusy(busy) {
        switching = busy;
        $("#rsm-overview-refresh").prop("disabled", busy);


        window.rsmOperations.updateButtons();
    }

    function showStatus(message) {
        $('#rsm-overview-status').text(message);
    }

    $(document).on('click', '.rsm-kvm-button', function () {
        window.rsmOperations.updateButtons();

        if (switching || this.disabled ||
            !window.rsmOperations.canSwitchKvm()) {
            return;
        }

        const serverId = $(this).attr('data-server-id');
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

        const tab = window.open('about:blank', '_blank');

        if (!tab) {
            window.rsmDialog.alert('Please allow pop-ups for this page.');
            return;
        }

        tab.opener = null;
        tab.document.title = 'Remote Server Manager';
        tab.document.body.textContent =
            'Selecting KVM port. Please wait...';

        setBusy(true);
        showStatus('Switching KVM port...');

        $.ajax({
            url: endpoint,
            method: 'POST',
            dataType: 'json',
            timeout: 65000,
            data: {
                action: 'server_kvm_switch',
                server_id: serverId,
                revision: revision
            }
        }).done(function (response) {
            try {
                if (response.ok !== true ||
                    response.synced !== true ||
                    response.server_id !== serverId) {
                    throw new Error('KVM selection not verified');
                }

                const url = new URL(response.kvm_url);

                if (url.protocol !== 'https:' ||
                    url.username || url.password) {
                    throw new Error('Invalid KVM WebGUI URL');
                }

                if (!tab.closed) {
                    tab.location.replace(url.href);
                }

                showStatus('KVM port selected');

            } catch (error) {
                tab.close();
                window.rsmDialog.alert(error.message);
            }

        }).fail(function (xhr) {
            tab.close();

            if (xhr.status === 409) {
                $('.rsm-overview-card')
                    .removeAttr('data-revision');
            }

            const message =
                xhr.responseJSON?.error ||
                'KVM switching failed - verify active port';

            window.rsmDialog.alert(message);

        }).always(function () {
            window.rsmOperations.refreshStatus();
            setBusy(false);
            window.rsmOperations.refreshStatus();
            $('#rsm-overview-refresh').trigger('click');
        });
    });

    window.rsmKvmSwitch = {
        isBusy: function () {
            return switching;
        }
    };

})(jQuery);

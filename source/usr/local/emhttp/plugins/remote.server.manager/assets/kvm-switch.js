(function ($) {
    'use strict';

    const endpoint =
        '/plugins/remote.server.manager/include/backend.php';

    let switching = false;

    function setBusy(busy) {
        switching = busy;
        $("#rsm-overview-refresh").prop("disabled", busy);


        $('.rsm-kvm-button').each(function () {
            $(this).prop(
                'disabled',
                busy || $(this).attr('data-enabled') !== 'true'
            );
        });
    }

    function showStatus(message) {
        $('#rsm-overview-status').text(message);
    }

    $(document).on('click', '.rsm-kvm-button', function () {
        if (switching || this.disabled) {
            return;
        }

        if (window.rsmServerOverview.isBusy()) {
            window.alert("Status refresh in progress. Please retry.");
            return;
        }

        const serverId = $(this).attr('data-server-id');

        if (!serverId ||
            !/^[a-z0-9][a-z0-9_-]{0,63}$/.test(serverId)) {
            return;
        }

        const tab = window.open('about:blank', '_blank');

        if (!tab) {
            window.alert('Please allow pop-ups for this page.');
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
                server_id: serverId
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
                window.alert(error.message);
            }

        }).fail(function (xhr) {
            tab.close();

            const message =
                xhr.responseJSON?.error ||
                'KVM switching failed - verify active port';

            window.alert(message);

        }).always(function () {
            setBusy(false);
            $('#rsm-overview-refresh').trigger('click');
        });
    });

    window.rsmKvmSwitch = {
        isBusy: function () {
            return switching;
        }
    };

})(jQuery);

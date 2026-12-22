(function ($) {
    'use strict';

    const endpoint =
        '/plugins/remote.server.manager/include/backend.php';

    function field(label, value) {
        return $('<div>')
            .addClass('rsm-overview-field')
            .append(
                $('<span>').text(label),
                $('<strong>').text(value)
            );
    }

    function serverCard(server, revision) {
        const card = $('<div>')
            .addClass('rsm-overview-card')
            .attr('data-server-id', server.id)
            .attr('data-revision', revision);

        const header = $('<div>')
            .addClass('rsm-overview-header')
            .append(
                $('<i>').addClass('fa fa-server'),
                $('<strong>').text(server.name)
            );

        if (server.local_host) {
            header.append(
                $('<span>')
                    .addClass('rsm-overview-label')
                    .text('Local Host')
            );
        }

        card.append(
            header,
            field('Management IP', server.management_ip),
            field('Operating System',
                server.os === 'unraid' ? 'Unraid' : 'Linux'),
            field('KVM Port', server.kvm.port_id),
            field('KVM Selection', 'Unknown').addClass('rsm-kvm-selection'),
            field('Video Link', 'Unknown').addClass('rsm-kvm-video'),
            field('USB Link', 'Unknown').addClass('rsm-kvm-usb'),
            field('Network Status', 'Not checked').addClass('rsm-network-status'),
            field('Power State', 'Unknown').addClass('rsm-kvm-power'),
            field('Power Management',
                server.power_management ? 'Enabled' : 'Disabled'),
            field('Remote Shutdown',
                server.remote_shutdown.enabled ? 'Enabled' : 'Disabled'),
            field('Configuration',
                server.enabled ? 'Enabled' : 'Disabled')
        );

        const actions = $('<div>')
            .addClass('rsm-overview-actions');

        actions.append(
            $('<button>')
                .attr('type', 'button')
                .prop('disabled', true)
                .addClass('rsm-start-button')
                .attr('data-server-id', server.id)
                .attr('data-server-name', server.name)
                .attr('data-eligible', String(
                    server.enabled === true &&
                    server.power_management === true &&
                    server.local_host === false
                ))
                .text('Start'),

            $('<button>')
                .attr('type', 'button')
                .prop('disabled', true)
                .addClass('rsm-shutdown-button')
                .attr('data-server-id', server.id)
                .attr('data-server-name', server.name)
                .attr('data-eligible', String(
                    server.enabled === true &&
                    server.remote_shutdown.enabled === true &&
                    server.local_host === false
                ))
                .text('Shut Down'),

            $('<button>')
                .attr('type', 'button')
                .prop('disabled', true)
                .addClass('rsm-kvm-button')
                .attr('data-server-id', server.id)
                .attr('data-enabled', String(server.enabled))
                .text('KVM'),

            $('<button>')
                .attr('type', 'button')
                .prop('disabled', !server.enabled)
                .text('WebGUI')
                .on('click', function () {
                    const url = new URL(server.webgui_url);

                    if (['http:', 'https:'].includes(url.protocol)) {
                        window.open(
                            url.href,
                            '_blank',
                            'noopener,noreferrer'
                        );
                    }
                })
        );

        card.append(actions);

        return card;
    }

    let networkRequest = null;
    let networkTimer = null;
    let registryLoading = false;

    function setNetworkStatus(card, value) {
        card.attr("data-network-observed-at", Date.now());

        const allowed = [
            'ONLINE',
            'UNREACHABLE',
            'UNKNOWN',
            'DISABLED'
        ];

        const state = allowed.includes(value)
            ? value
            : 'UNKNOWN';

        card.find('.rsm-network-status strong')
            .removeClass(
                'rsm-network-online ' +
                'rsm-network-unreachable ' +
                'rsm-network-unknown'
            )
            .addClass(
                state === 'ONLINE'
                    ? 'rsm-network-online'
                    : state === 'UNREACHABLE'
                        ? 'rsm-network-unreachable'
                        : 'rsm-network-unknown'
            )
            .text(state);
    }

    function refreshNetwork() {
        clearTimeout(networkTimer);

        if (networkRequest || registryLoading) {
            return;
        }

        if (!$('#rsm-overview-grid').length) {
            return;
        }

        networkRequest = $.ajax({
            url: endpoint,
            method: 'POST',
            dataType: 'json',
            timeout: 15000,
            data: {
                action: 'server_network'
            }
        }).done(function (response) {
            const states = new Map();

            if (response.ok === true &&
                Array.isArray(response.servers)) {
                response.servers.forEach(function (server) {
                    states.set(server.id, server.network);
                });
            }

            $('.rsm-overview-card').each(function () {
                const card = $(this);
                const id = card.attr('data-server-id');

                setNetworkStatus(
                    card,
                    states.get(id) || 'UNKNOWN'
                );
            });

        }).fail(function () {
            $('.rsm-overview-card').each(function () {
                setNetworkStatus($(this), 'UNKNOWN');
            });

        }).always(function () {
            networkRequest = null;

            if (!registryLoading) {
                networkTimer = setTimeout(
                    refreshNetwork,
                    30000
                );
            }
        });
    }

    let kvmRequest = null;
    let kvmTimer = null;

    function setKvmField(card, selector, value, state) {
        card.find(selector + ' strong')
            .removeClass(
                'rsm-kvm-positive ' +
                'rsm-kvm-negative ' +
                'rsm-kvm-neutral'
            )
            .addClass('rsm-kvm-' + state)
            .text(value);
    }

    function resetKvmStatus(message) {
        $('.rsm-overview-card').each(function () {
            const card = $(this);

            setKvmField(card, '.rsm-kvm-selection',
                message, 'neutral');
            setKvmField(card, '.rsm-kvm-video',
                'Unknown', 'neutral');
            setKvmField(card, '.rsm-kvm-usb',
                'Unknown', 'neutral');
            setKvmField(card, '.rsm-kvm-power',
                'UNKNOWN', 'neutral');
        });
    }

    function renderKvmStatus(response) {
        if (response.ok !== true ||
            !Array.isArray(response.servers)) {
            resetKvmStatus('Unknown');
            return;
        }

        const states = new Map();

        response.servers.forEach(function (server) {
            states.set(server.id, server);
        });

        $('.rsm-overview-card').each(function () {
            const card = $(this);
            const id = card.attr('data-server-id');
            const state = states.get(id);

            if (!state) {
                setKvmField(card, '.rsm-kvm-selection',
                    'Unknown', 'neutral');
                setKvmField(card, '.rsm-kvm-video',
                    'Unknown', 'neutral');
                setKvmField(card, '.rsm-kvm-usb',
                    'Unknown', 'neutral');
                setKvmField(card, '.rsm-kvm-power',
                    'UNKNOWN', 'neutral');
                return;
            }

            setKvmField(
                card,
                '.rsm-kvm-selection',
                !state.port_matched
                    ? 'PORT MISMATCH'
                    : state.selected ? 'ACTIVE' : 'Inactive',
                !state.port_matched
                    ? 'negative'
                    : state.selected ? 'positive' : 'neutral'
            );

            [
                ['.rsm-kvm-video', state.video_connected],
                ['.rsm-kvm-usb', state.usb_connected]
            ].forEach(function (entry) {
                const connected = entry[1];

                setKvmField(
                    card,
                    entry[0],
                    connected === true
                        ? 'Connected'
                        : connected === false
                            ? 'Disconnected' : 'Unknown',
                    connected === true ? 'positive' : 'neutral'
                );
            });

            setKvmField(
                card,
                '.rsm-kvm-power',
                state.power || 'UNKNOWN',
                state.power === 'ON'
                    ? 'positive'
                    : state.power === 'PORT MISMATCH'
                        ? 'negative' : 'neutral'
            );
        });
    }

    function configBusy() {
        return Boolean(
            window.rsmServerConfig &&
            window.rsmServerConfig.isBusy()
        );
    }

    function refreshKvm() {
        if (configBusy()) {
            clearTimeout(kvmTimer);
            kvmTimer = setTimeout(refreshKvm, 5000);
            return;
        }

        clearTimeout(kvmTimer);

        if (window.rsmKvmSwitch.isBusy() ||
            window.rsmOperations.isBusy()) {
            kvmTimer = setTimeout(refreshKvm, 5000);
            return;
        }

        if (kvmRequest || registryLoading) {
            return;
        }

        if (!$('#rsm-overview-grid').length) {
            return;
        }

        kvmRequest = $.ajax({
            url: endpoint,
            method: 'POST',
            dataType: 'json',
            timeout: 30000,
            data: {
                action: 'server_kvm'
            }
        }).done(renderKvmStatus)
          .fail(function (xhr) {
              resetKvmStatus(
                  xhr.status === 409 ? 'Busy' : 'Unavailable'
              );
          }).always(function () {
              kvmRequest = null;

              if (!registryLoading) {
                  kvmTimer = setTimeout(refreshKvm, 30000);
              }
          });
    }

    function loadServers() {
        if (configBusy()) {
            return;
        }

        if (registryLoading || window.rsmKvmSwitch.isBusy()) {
            return;
        }
        registryLoading = true;
        clearTimeout(kvmTimer);

        if (kvmRequest) {
            kvmRequest.abort();
        }
        clearTimeout(networkTimer);

        if (networkRequest) {
            networkRequest.abort();
        }
        const grid = $('#rsm-overview-grid');
        const status = $('#rsm-overview-status');
        const refresh = $('#rsm-overview-refresh');

        grid.empty();
        status.text('Loading server registry...');
        refresh.prop('disabled', true);

        $.ajax({
            url: endpoint,
            method: 'POST',
            dataType: 'json',
            timeout: 15000,
            data: {
                action: 'server_list'
            }
        }).done(function (response) {
            if (response.ok !== true ||
                typeof response.revision !== 'string' ||
                !/^[a-f0-9]{64}$/.test(response.revision) ||
                !Array.isArray(response.servers)) {
                status.text('Invalid server registry response');
                return;
            }

            response.servers.forEach(function (server) {
                grid.append(serverCard(server, response.revision));
            });

            status.text(
                response.servers.length === 0
                    ? 'No servers yet. Set up the KVM Connection, ' +
                        'then add servers under Configure Servers.'
                    : response.servers.length + ' configured servers'
            );

        }).fail(function (xhr) {
            status.text(
                'Unable to load server registry (HTTP ' +
                xhr.status + ')'
            );
        }).always(function () {
            refresh.prop('disabled', false);
            registryLoading = false;
            refreshNetwork();
            refreshKvm();
        });
    }

    window.rsmServerOverview = {
        isBusy: function () {
            return registryLoading ||
                kvmRequest !== null ||
                configBusy();
        }
    };

    $(function () {
        $('#rsm-overview-refresh').on('click', loadServers);
        loadServers();
    });

})(jQuery);

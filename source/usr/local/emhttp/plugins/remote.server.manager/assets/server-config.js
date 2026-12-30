(function ($) {
    'use strict';

    const endpoint =
        '/plugins/remote.server.manager/include/backend.php';

    let opened = false;
    let requesting = false;
    let config = null;
    let revision = null;
    let original = null;
    let expanded = new Set();
    let newProfiles = new Set();

    function request(data) {
        return $.ajax({
            url: endpoint,
            method: 'POST',
            dataType: 'json',
            timeout: 15000,
            data: data
        });
    }

    function setStatus(message, type) {
        $('#rsm-config-status')
            .removeClass('rsm-config-error rsm-config-success')
            .addClass(type ? 'rsm-config-' + type : '')
            .text(message);
    }

    function isDirty() {
        return config !== null &&
            JSON.stringify(config) !== original;
    }

    function canOpen() {
        return !opened &&
            !requesting &&
            window.rsmOperations &&
            window.rsmOperations.canSwitchKvm();
    }

    function updateButtons() {
        $('#rsm-config-open')
            .prop('disabled', !canOpen());

        $('#rsm-config-add')
            .prop('disabled', requesting || !config);

        $('#rsm-config-save')
            .prop('disabled',
                requesting || !config || !isDirty());

        $('#rsm-config-cancel')
            .prop('disabled', requesting);
    }

    function setRequesting(value) {
        requesting = value;

        $('#rsm-config-list')
            .find('input, select, button')
            .prop('disabled', value);

        if (!value && config) {
            renderProfiles();
        }

        updateButtons();
    }

    function changed() {
        setStatus(
            isDirty() ? 'Unsaved changes' : 'No changes'
        );

        updateButtons();
    }

    function textField(label, value, callback, options) {
        options = options || {};

        const field = $('<label>')
            .addClass('rsm-config-field');

        $('<span>').text(label).appendTo(field);

        const input = $('<input>')
            .attr('type', options.type || 'text')
            .val(value)
            .appendTo(field);

        if (options.min !== undefined) {
            input.attr('min', options.min);
        }

        if (options.max !== undefined) {
            input.attr('max', options.max);
        }

        if (options.type === 'number') {
            input.attr('step', 1);
        }

        if (options.readonly) {
            input.prop('readonly', true);
        }

        input.on('input', function () {
            const raw = $(this).val();

            callback(
                options.type === 'number'
                    ? (raw === '' ? null : Number(raw))
                    : raw
            );

            changed();
        });

        return field;
    }

    function selectField(label, value, choices, callback) {
        const field = $('<label>')
            .addClass('rsm-config-field');

        $('<span>').text(label).appendTo(field);

        const select = $('<select>').appendTo(field);

        choices.forEach(function (choice) {
            $('<option>')
                .val(choice.value)
                .text(choice.label)
                .appendTo(select);
        });

        select.val(value);

        select.on('change', function () {
            callback($(this).val());
            changed();
        });

        return field;
    }

    function checkboxField(label, value, callback, disabled) {
        const field = $('<label>')
            .addClass('rsm-config-checkbox');

        $('<input>')
            .attr('type', 'checkbox')
            .prop('checked', value)
            .prop('disabled', Boolean(disabled))
            .on('change', function () {
                callback($(this).prop('checked'));
                changed();
            })
            .appendTo(field);

        $('<span>').text(label).appendTo(field);

        return field;
    }

    function renderProfile(server) {
        const protectedHost =
            server.local_host && !newProfiles.has(server);

        const anotherLocalHost = config.servers.some(
            item => item !== server && item.local_host
        );

        const profile = $('<div>')
            .addClass('rsm-config-profile');

        const header = $('<div>')
            .addClass('rsm-config-profile-header')
            .appendTo(profile);

        $('<i>')
            .addClass('fa fa-server')
            .appendTo(header);

        const name = $('<span>')
            .addClass('rsm-config-profile-name')
            .text(server.name || 'New Server')
            .appendTo(header);

        const summary = $('<span>')
            .addClass('rsm-config-profile-summary')
            .appendTo(header);

        function updateSummary() {
            name.text(server.name || 'New Server');

            summary.text(
                (server.management_ip || 'No IP') +
                ' | KVM ' + server.kvm.port_id +
                (server.local_host ? ' | Local Host' : '') +
                (!server.enabled ? ' | Disabled' : '')
            );
        }

        updateSummary();

        const actions = $('<div>')
            .addClass('rsm-config-profile-actions')
            .appendTo(header);

        $('<button>')
            .attr('type', 'button')
            .text(expanded.has(server) ? 'Close' : 'Edit')
            .on('click', function () {
                if (expanded.has(server)) {
                    expanded.delete(server);
                } else {
                    expanded.add(server);
                }

                renderProfiles();
            })
            .appendTo(actions);

        $('<button>')
            .attr('type', 'button')
            .text('Remove')
            .prop('disabled', protectedHost)
            .on('click', function () {
                if (protectedHost) {
                    return;
                }

                window.rsmDialog.confirm(
                    'Remove ' + (server.name || 'new server') +
                    ' from configuration?',
                    function () {
                        config.servers = config.servers.filter(
                            function (item) {
                                return item !== server;
                            }
                        );

                        expanded.delete(server);
                        newProfiles.delete(server);

                        renderProfiles();
                        changed();
                    }
                );
            })
            .appendTo(actions);

        const fields = $('<div>')
            .addClass('rsm-config-fields')
            .prop('hidden', !expanded.has(server))
            .appendTo(profile);

        fields.append(
            textField('Server ID', server.id, function (v) {
                server.id = v;
            }, {
                readonly: !newProfiles.has(server)
            }),

            textField('Server Name', server.name, function (v) {
                server.name = v;
                updateSummary();
            }),

            textField(
                'Management IP',
                server.management_ip,
                function (v) {
                    server.management_ip = v;
                    updateSummary();
                }
            ),

            textField(
                'WebGUI URL',
                server.webgui_url,
                function (v) {
                    server.webgui_url = v;
                },
                { type: 'url' }
            ),

            selectField(
                'Operating System',
                server.os,
                [
                    { value: 'unraid', label: 'Unraid' },
                    { value: 'linux', label: 'Linux' }
                ],
                function (v) {
                    server.os = v;
                }
            ),

            textField(
                'KVM Port Index',
                server.kvm.port,
                function (v) {
                    server.kvm.port = v;
                },
                {
                    type: 'number',
                    min: 0,
                    max: 255,
                    readonly: protectedHost
                }
            ),

            textField(
                'KVM Port ID',
                server.kvm.port_id,
                function (v) {
                    server.kvm.port_id = v;
                    updateSummary();
                },
                { readonly: protectedHost }
            ),

            textField(
                'Boot Timeout (seconds)',
                server.timeouts.boot,
                function (v) {
                    server.timeouts.boot = v;
                },
                { type: 'number', min: 30, max: 3600 }
            ),

            textField(
                'Shutdown Timeout (seconds)',
                server.timeouts.shutdown,
                function (v) {
                    server.timeouts.shutdown = v;
                },
                { type: 'number', min: 30, max: 3600 }
            ),

            textField(
                'SSH Port',
                server.remote_shutdown.ssh_port,
                function (v) {
                    server.remote_shutdown.ssh_port = v;
                },
                { type: 'number', min: 1, max: 65535 }
            ),

            textField(
                'Poll Interval (seconds)',
                server.timeouts.poll_interval,
                function (v) {
                    server.timeouts.poll_interval = v;
                },
                { type: 'number', min: 1, max: 30 }
            ),

            checkboxField(
                'Enabled',
                server.enabled,
                function (v) {
                    server.enabled = v;
                    updateSummary();
                }
            ),

            checkboxField(
                'Local Host',
                server.local_host,
                function (v) {
                    server.local_host = v;

                    if (v) {
                        server.power_management = false;
                        server.remote_shutdown.enabled = false;
                    }

                    renderProfiles();
                },
                protectedHost || anotherLocalHost
            ),

            checkboxField(
                'Power Management',
                server.power_management,
                function (v) {
                    server.power_management = v;
                },
                server.local_host
            ),

            checkboxField(
                'Remote Shutdown (SSH)',
                server.remote_shutdown.enabled,
                function (v) {
                    server.remote_shutdown.enabled = v;
                },
                server.local_host
            )
        );

        return profile;
    }

    function renderProfiles() {
        const list = $('#rsm-config-list').empty();

        if (!config) {
            return;
        }

        if (config.servers.length === 0) {
            $('<p>')
                .text('No servers configured.')
                .appendTo(list);
        }

        config.servers.forEach(function (server) {
            list.append(renderProfile(server));
        });
    }

    function addServer() {
        if (!config || requesting) {
            return;
        }

        const server = {
            id: '',
            name: '',
            management_ip: '',
            webgui_url: '',
            os: 'linux',
            enabled: false,
            local_host: false,
            power_management: false,
            remote_shutdown: {
                enabled: false,
                ssh_port: 22
            },
            kvm: {
                provider: 'glinet-kvm',
                port: null,
                port_id: ''
            },
            timeouts: {
                boot: 300,
                shutdown: 300,
                poll_interval: 5
            }
        };

        config.servers.push(server);
        expanded.add(server);
        newProfiles.add(server);

        renderProfiles();
        changed();
    }

    function closeEditor(refresh) {
        opened = false;
        config = null;
        revision = null;
        original = null;

        expanded.clear();
        newProfiles.clear();

        $('#rsm-config-panel').prop('hidden', true);
        $('#rsm-config-list').empty();
        $('#rsm-overview-grid').prop('hidden', false);
        $('#rsm-overview-refresh').prop('disabled', false);

        window.rsmOperations.refreshStatus();

        if (refresh) {
            $('#rsm-overview-refresh').trigger('click');
        }

        updateButtons();
    }

    function validResponse(data) {
        return data &&
            data.ok === true &&
            typeof data.revision === 'string' &&
            /^[a-f0-9]{64}$/.test(data.revision) &&
            data.config &&
            data.config.schema_version === 1 &&
            Array.isArray(data.config.servers);
    }

    function errorMessage(xhr, fallback) {
        return xhr.responseJSON &&
            typeof xhr.responseJSON.error === 'string'
                ? xhr.responseJSON.error
                : fallback;
    }

    function openEditor() {
        if (!canOpen()) {
            return;
        }

        opened = true;

        $('#rsm-config-panel').prop('hidden', false);
        $('#rsm-overview-grid').prop('hidden', true);
        $('#rsm-overview-refresh').prop('disabled', true);

        window.rsmOperations.updateButtons();

        setRequesting(true);
        setStatus('Loading configuration...');

        request({
            action: 'server_config_get'
        }).done(function (data) {
            if (!validResponse(data)) {
                setStatus('Invalid configuration response', 'error');
                return;
            }

            config = data.config;
            revision = data.revision;
            original = JSON.stringify(config);

            renderProfiles();
            setStatus('Configuration loaded');

        }).fail(function (xhr) {
            setStatus(
                errorMessage(xhr, 'Unable to load configuration'),
                'error'
            );

        }).always(function () {
            setRequesting(false);
        });
    }

    function changedPowerTargets() {
        const previous = JSON.parse(original);

        return config.servers.filter(function (server) {
            if (!server.power_management) {
                return false;
            }

            const old = previous.servers.find(
                item => item.id === server.id
            );

            return !old ||
                !old.power_management ||
                (!old.enabled && server.enabled) ||
                old.management_ip !== server.management_ip ||
                old.kvm.provider !== server.kvm.provider ||
                old.kvm.port !== server.kvm.port ||
                old.kvm.port_id !== server.kvm.port_id;
        });
    }

    function saveConfiguration() {
        if (!config || requesting || !isDirty()) {
            return;
        }

        const targets = changedPowerTargets();
        let message = 'Save server configuration?';

        if (targets.length > 0) {
            const details = targets.map(function (server) {
                return server.name + ' | ' +
                    server.management_ip + ' | KVM ' +
                    server.kvm.port_id +
                    ' (Index ' + server.kvm.port + ')';
            }).join('\n');

            message =
                'Power management configuration changed:\n\n' +
                details +
                '\n\nVerify the physical KVM and ATX connections ' +
                'before saving.\n\n' +
                'Save these assignments?';
        }

        window.rsmDialog.confirm(message, function () {
            if (!config || requesting || !isDirty()) {
                window.rsmDialog.alert(
                    'Nothing was saved. The configuration was ' +
                    'reloaded or is still being processed.'
                );
                return;
            }

            setRequesting(true);
            setStatus('Saving configuration...');

            let saved = false;

            request({
                action: 'server_config_save',
                revision: revision,
                config: JSON.stringify(config)
            }).done(function (data) {
                if (!validResponse(data)) {
                    setStatus(
                        'Invalid save response. Reload before retrying.',
                        'error'
                    );

                    return;
                }

                saved = true;

            }).fail(function (xhr) {
                setStatus(
                    errorMessage(
                        xhr,
                        'Save result uncertain. Reload before retrying.'
                    ),
                    'error'
                );

            }).always(function () {
                setRequesting(false);

                if (saved) {
                    closeEditor(true);
                }
            });
        });
    }

    window.rsmServerConfig = {
        isBusy: function () {
            return opened || requesting;
        },
        updateButtons: updateButtons
    };

    $(function () {
        $('#rsm-config-open').on('click', openEditor);
        $('#rsm-config-add').on('click', addServer);
        $('#rsm-config-save').on('click', saveConfiguration);

        $('#rsm-config-cancel').on('click', function () {
            if (requesting) {
                return;
            }

            if (!isDirty()) {
                closeEditor(true);
                return;
            }

            window.rsmDialog.confirm(
                'Discard unsaved changes?',
                function () {
                    closeEditor(true);
                }
            );
        });

        updateButtons();
        setInterval(updateButtons, 1000);
    });

})(jQuery);

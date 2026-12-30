'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(
    path.join(
        __dirname,
        '../source/usr/local/emhttp/plugins/remote.server.manager/assets/server-operations.js'
    ),
    'utf8'
);

let passed = 0;

function pass(name) {
    passed++;
    console.log(
        `PASS ${String(passed).padStart(2, '0')} - ${name}`
    );
}

function createEnvironment() {
    const elements = new Map();
    const handlers = new Map();
    const requests = [];

    let now = 1700000000000;
    let kvmBusy = false;
    let overviewBusy = false;
    let configBusy = false;
    let confirmed = true;
    let typedMessage = null;
    let answer = null;
    let cardPresent = true;
    let ready = null;
    const alerts = [];

    const document = {};

    function element(selector) {
        selector = selector.replace(/\[.*\]$/, '');

        if (!elements.has(selector)) {
            elements.set(selector, {
                disabled: true,
                textValue: '',
                attrs: {}
            });
        }

        return elements.get(selector);
    }

    const card = element('.rsm-overview-card');

    card.attrs['data-revision'] = 'a'.repeat(64);
    card.attrs['data-network-observed-at'] = String(now);

    const start = element('.rsm-start-button');
    start.attrs['data-eligible'] = 'true';
    start.attrs['data-server-id'] = 'test-server';
    start.attrs['data-server-name'] = 'Test Server';

    const shutdown = element('.rsm-shutdown-button');
    shutdown.attrs['data-eligible'] = 'true';
    shutdown.attrs['data-server-id'] = 'test-server';
    shutdown.attrs['data-server-name'] = 'Test Server';

    const kvm = element('.rsm-kvm-button');
    kvm.attrs['data-enabled'] = 'true';

    element('.rsm-network-status strong').textValue =
        'UNREACHABLE';

    element('.rsm-kvm-power strong').textValue = 'OFF';
    element('.rsm-kvm-selection strong').textValue = 'SELECTED';

    function $(selector) {
        if (typeof selector === 'function') {
            ready = selector;
            return;
        }

        const item = typeof selector === 'string'
            ? element(selector)
            : selector;

        const api = {
            length: cardPresent ? 1 : 0,

            text(value) {
                if (value === undefined) {
                    return item.textValue || '';
                }

                item.textValue = value;
                return api;
            },

            prop(name, value) {
                if (value === undefined) {
                    return item[name];
                }

                item[name] = value;
                return api;
            },

            attr(name) {
                return item.attrs?.[name];
            },

            closest(name) {
                return $(name);
            },

            find(name) {
                return $(name);
            },

            each(callback) {
                callback.call(item);
                return api;
            },

            scrollTop() {
                return api;
            },

            trigger() {
                return api;
            },

            on(event, target, callback) {
                handlers.set(`${event}:${target}`, callback);
                return api;
            }
        };

        return api;
    }

    $.ajax = function (options) {
        const callbacks = {};

        const request = {
            data: options.data,
            callbacks,
            aborted: false
        };

        requests.push(request);

        const chain = {
            abort() {
                request.aborted = true;
                callbacks.fail({ status: 0 });
                callbacks.always();
            },

            done(fn) {
                callbacks.done = fn;
                return chain;
            },

            fail(fn) {
                callbacks.fail = fn;
                return chain;
            },

            always(fn) {
                callbacks.always = fn;
                return chain;
            }
        };

        return chain;
    };

    const window = {
        rsmKvmSwitch: {
            isBusy: () => kvmBusy
        },

        rsmServerOverview: {
            isBusy: () => overviewBusy
        },

        rsmServerConfig: {
            isBusy: () => configBusy
        },

        confirm: () => confirmed,
        alert: () => {},

        // dialogs.js is loaded by the page; this mirrors its
        // browser fallback.
        rsmDialog: {
            confirm: (message, onConfirm) => {
                if (confirmed === 'later') {
                    answer = onConfirm;
                } else if (confirmed) {
                    onConfirm();
                }
            },
            confirmTyped: (message, onConfirm) => {
                typedMessage = message;

                if (confirmed) {
                    onConfirm();
                }
            },
            alert: message => { alerts.push(message); }
        }
    };

    vm.runInNewContext(source, {
        jQuery: $,
        window,
        document,
        Date: class extends Date {
            static now() { return now; }
        },
        setInterval: () => {},
        console
    });

    function respond(data) {
        const request = requests.at(-1);

        assert.ok(request);
        assert.equal(request.data.action, 'job_status');

        request.callbacks.done(data);
        request.callbacks.always();
    }

    function status(persistent, runtime, extra = {}) {
        window.rsmOperations.refreshStatus();

        respond({
            ok: true,
            active: false,
            power_pending: false,
            power_enabled:
                persistent === 'enabled' &&
                runtime === 'present',
            power_persistent_state: persistent,
            power_runtime_state: runtime,
            job: { status: 'idle' },
            last_power: null,
            log: '',
            timestamp: Math.floor(now / 1000),
            ...extra
        });
    }

    function clickPower(enabled) {
        const id = enabled
            ? 'rsm-power-enable'
            : 'rsm-power-disable';

        const handler = handlers.get(
            'click:#rsm-power-enable, #rsm-power-disable'
        );

        assert.equal(typeof handler, 'function');

        const button = element(`#${id}`);
        button.id = id;

        handler.call(button);
    }

    return {
        element,
        window,
        requests,
        status,
        respond,
        clickPower,
        alerts,
        typedMessage: () => typedMessage,

        clickStart() {
            handlers.get('click:.rsm-start-button')
                .call(element('.rsm-start-button'));
        },

        clickResolve() {
            handlers.get('click:#rsm-pending-resolve')
                .call(element('#rsm-pending-resolve'));
        },

        proceed: () => answer(),

        // The page start-up sends a status request.
        poll: () => ready(),
        removeCard() { cardPresent = false; },

        clickShutdown() {
            handlers.get('click:.rsm-shutdown-button')
                .call(element('.rsm-shutdown-button'));
        },

        advanceTime(ms) {
            now += ms;
            window.rsmOperations.updateButtons();
        },

        setKvmBusy(value) {
            kvmBusy = value;
            window.rsmOperations.updateButtons();
        },

        setOverviewBusy(value) {
            overviewBusy = value;
            window.rsmOperations.updateButtons();
        },

        setConfigBusy(value) {
            configBusy = value;
            window.rsmOperations.updateButtons();
        },

        setConfirmed(value) {
            confirmed = value;
        }
    };
}

function assertButtons(env, enable, disable, start, kvm) {
    assert.equal(
        env.element('#rsm-power-enable').disabled,
        !enable,
        'Enable button'
    );

    assert.equal(
        env.element('#rsm-power-disable').disabled,
        !disable,
        'Disable button'
    );

    assert.equal(
        env.element('.rsm-start-button').disabled,
        !start,
        'Start button'
    );

    assert.equal(
        env.element('.rsm-kvm-button').disabled,
        !kvm,
        'KVM button'
    );
}

console.log('=== Power Management UI State Matrix ===');

const matrix = [
    ['enabled', 'present', 'ENABLED', false, true, true],
    ['enabled', 'absent', 'OUT OF SYNC', true, true, false],
    ['enabled', 'invalid', 'INVALID RUNTIME STATE', true, true, false],

    ['disabled', 'present', 'OUT OF SYNC', true, true, false],
    ['disabled', 'absent', 'DISABLED', true, false, false],
    ['disabled', 'invalid', 'INVALID RUNTIME STATE', true, true, false],

    ['missing', 'present', 'OUT OF SYNC', true, true, false],
    ['missing', 'absent', 'NOT CONFIGURED', true, true, false],
    ['missing', 'invalid', 'INVALID RUNTIME STATE', true, true, false],

    ['invalid', 'present', 'INVALID SETTINGS', true, true, false],
    ['invalid', 'absent', 'INVALID SETTINGS', true, true, false],
    ['invalid', 'invalid', 'INVALID SETTINGS', true, true, false],

    ['unavailable', 'present', 'STORAGE UNAVAILABLE', false, false, false],
    ['unavailable', 'absent', 'STORAGE UNAVAILABLE', false, false, false],
    ['unavailable', 'invalid', 'STORAGE UNAVAILABLE', false, false, false]
];

for (const row of matrix) {
    const [
        persistent, runtime, label,
        enable, disable, start
    ] = row;

    const env = createEnvironment();

    env.status(persistent, runtime);

    assert.equal(
        env.element('#rsm-power-enabled').textValue,
        label
    );

    assert.equal(
        env.element('#rsm-power-persistent').textValue,
        {
            enabled: 'Enabled',
            disabled: 'Disabled',
            missing: 'Not configured',
            invalid: 'Invalid settings file',
            unavailable: 'Flash drive unavailable'
        }[persistent]
    );

    assert.equal(
        env.element('#rsm-power-runtime').textValue,
        {
            present: 'Yes',
            absent: 'No',
            invalid: 'Invalid state, disable and enable again'
        }[runtime]
    );

    assertButtons(env, enable, disable, start, true);

    pass(`Persistent=${persistent} Runtime=${runtime}`);
}

console.log('\n=== UI Safety Preconditions ===');

{
    const env = createEnvironment();

    env.status('enabled', 'present', {
        power_pending: true
    });

    assertButtons(env, false, false, false, false);
    pass('Pending operation blocks all controls');
}

{
    const env = createEnvironment();

    env.status('enabled', 'present', {
        active: true
    });

    assertButtons(env, false, false, false, false);
    pass('Active worker blocks all controls');
}

{
    const env = createEnvironment();

    env.status('enabled', 'present');
    env.setKvmBusy(true);

    assertButtons(env, false, false, false, false);
    pass('Active KVM operation blocks all controls');
}

{
    const env = createEnvironment();

    env.status('enabled', 'present');
    env.setOverviewBusy(true);

    assertButtons(env, false, false, false, false);
    pass('Overview refresh blocks all controls');
}

{
    const env = createEnvironment();

    env.status('enabled', 'present');
    env.setConfigBusy(true);

    assertButtons(env, false, false, true, true);
    pass('Configuration editor blocks settings changes');
}

{
    const env = createEnvironment();

    env.status('enabled', 'present');
    env.advanceTime(10001);

    assertButtons(env, false, false, false, false);
    pass('Stale status blocks all controls');
}

{
    const env = createEnvironment();

    env.status(undefined, undefined, {
        power_enabled: true
    });

    assertButtons(env, false, false, false, true);

    assert.equal(
        env.element('#rsm-power-enabled').textValue,
        'UNKNOWN'
    );

    pass('Missing state fields cannot enable Start');
}

{
    const env = createEnvironment();

    env.status('disabled', 'present', {
        power_enabled: true
    });

    assertButtons(env, true, true, false, true);
    pass('Contradictory API boolean cannot enable Start');
}

{
    const env = createEnvironment();

    delete env.window.rsmServerConfig;

    env.status('enabled', 'present');

    assertButtons(env, false, false, true, true);
    pass('Settings controls safe before config initialization');
}

console.log('\n=== Explicit Settings Actions ===');

{
    const env = createEnvironment();

    env.status('enabled', 'absent');
    env.clickPower(false);

    const request = env.requests.at(-1);

    assert.equal(request.data.action, 'power_settings_save');
    assert.equal(request.data.power_enabled, '0');

    assertButtons(env, false, false, false, false);

    pass('Inconsistent state permits explicit Disable');
}

{
    const env = createEnvironment();

    env.status('enabled', 'absent');
    env.clickPower(true);

    const request = env.requests.at(-1);

    assert.equal(request.data.action, 'power_settings_save');
    assert.equal(request.data.power_enabled, '1');

    pass('Inconsistent state permits explicit Enable');
}

{
    const env = createEnvironment();

    env.status('enabled', 'absent');
    env.setConfirmed(false);

    const before = env.requests.length;

    env.clickPower(false);

    assert.equal(env.requests.length, before);
    pass('Cancelled confirmation sends no request');
}

{
    const env = createEnvironment();

    env.status('enabled', 'present');

    const before = env.requests.length;

    env.clickPower(true);

    assert.equal(env.requests.length, before);
    pass('Disabled Enable button sends no request');
}

{
    const env = createEnvironment();

    env.status('enabled', 'absent');
    env.clickPower(false);

    const request = env.requests.at(-1);

    request.callbacks.fail({
        status: 503,
        responseJSON: {
            error: 'Simulated persistence failure'
        }
    });

    request.callbacks.always();

    assertButtons(env, false, false, false, false);

    env.respond({
        ok: true,
        active: false,
        power_pending: false,
        power_enabled: false,
        power_persistent_state: 'enabled',
        power_runtime_state: 'absent',
        job: { status: 'idle' }
    });

    assertButtons(env, true, true, false, true);

    env.clickPower(false);

    assert.equal(
        env.requests.at(-1).data.power_enabled,
        '0'
    );

    pass('Failed Disable can be retried without enabling power');
}

console.log('\n=== Remote Shutdown ===');

function onlineEnvironment() {
    const env = createEnvironment();

    env.element('.rsm-network-status strong').textValue = 'ONLINE';
    env.status('enabled', 'present');

    return env;
}

function answerPrecheck(env, data) {
    const request = env.requests.at(-1);

    assert.equal(request.data.action, 'shutdown_precheck');
    request.callbacks.done({ ok: true, ready: true, mounts: [], ...data });
    return request;
}

{
    const disabled = env =>
        env.element('.rsm-shutdown-button').disabled;

    assert.equal(disabled(onlineEnvironment()), false);

    const offline = createEnvironment();
    offline.status('enabled', 'present');
    assert.equal(disabled(offline), true);

    const env = onlineEnvironment();
    env.status('disabled', 'absent');
    assert.equal(disabled(env), true);
    env.status('enabled', 'present', { power_pending: true });
    assert.equal(disabled(env), true);
    env.element('.rsm-shutdown-button').attrs['data-eligible'] = 'false';
    env.status('enabled', 'present');
    assert.equal(disabled(env), true);

    pass('Shutdown only for enabled servers that are online');
}

{
    const env = onlineEnvironment();
    env.clickShutdown();

    const precheck = env.requests.at(-1);
    const count = env.requests.length;
    precheck.callbacks.done({ ok: true, ready: false, mounts: [] });
    assert.equal(env.requests.length, count);
    assert.match(env.alerts[0], /not set up/);

    pass('Missing SSH setup reported before the confirmation');
}

{
    const env = onlineEnvironment();
    env.setConfirmed(false);
    env.clickShutdown();

    const count = env.requests.length;
    answerPrecheck(env, { mounts: ['/mnt/remotes/backup'] });
    assert.equal(env.requests.length, count);
    assert.match(env.typedMessage(), /Shut down Test Server\?/);
    assert.match(env.typedMessage(), /WARNING[^]*\/mnt\/remotes\/backup/);

    pass('Cancelled shutdown sends nothing, mounted shares shown');
}

{
    const env = onlineEnvironment();
    env.clickShutdown();

    // jQuery runs "always" after "done"; the dialog answer comes later.
    const precheck = env.requests.at(-1);
    env.setConfirmed(false);
    precheck.callbacks.done({ ok: true, ready: true, mounts: [] });
    precheck.callbacks.always();
    env.setConfirmed(true);
    env.clickShutdown();

    const second = env.requests.at(-1);
    second.callbacks.always();
    second.callbacks.done({ ok: true, ready: true, mounts: [] });

    const start = env.requests.at(-1);
    assert.equal(start.data.operation, 'server_shutdown');
    assert.equal(start.data.confirmation, 'y');
    assert.equal(start.data.server_id, 'test-server');

    start.callbacks.done({ ok: true, job_id: 'job-1' });
    start.callbacks.always();
    env.respond({
        ok: true, active: false, power_pending: false,
        power_enabled: true, power_persistent_state: 'enabled',
        power_runtime_state: 'present',
        job: {
            id: 'job-1', action: 'server_shutdown',
            server_id: 'test-server', status: 'failed'
        }
    });
    assert.match(env.alerts.at(-1), /not confirmed/);

    pass('Confirmed shutdown sent, failure shown as a warning');
}

console.log('\n=== Answers Given After a Delay ===');

function openStartDialog() {
    const env = createEnvironment();

    env.status('enabled', 'present');
    env.setConfirmed('later');
    env.clickStart();

    return env;
}

const starts = env => env.requests.filter(
    request => request.data.operation === 'server_start'
).length;

{
    const env = openStartDialog();

    env.setOverviewBusy(true);
    assert.equal(env.element('.rsm-start-button').disabled, true);
    env.proceed();

    assert.equal(starts(env), 1);
    assert.equal(env.alerts.length, 0);
    pass('KVM check does not drop a confirmed start');
}

{
    const env = openStartDialog();

    env.poll();
    const poll = env.requests.at(-1);
    assert.equal(poll.data.action, 'job_status');
    env.proceed();

    assert.equal(poll.aborted, true);
    assert.equal(starts(env), 1);
    assert.equal(env.requests.at(-1).data.operation, 'server_start');
    assert.equal(env.element('.rsm-start-button').disabled, true);
    pass('Status request does not drop a confirmed start');
}

for (const [name, change, message] of [
    ['server online', env => {
        env.element('.rsm-network-status strong').textValue = 'ONLINE';
    }, /already online/],
    ['server powered on', env => {
        env.element('.rsm-kvm-power strong').textValue = 'ON';
    }, /already powered on/],
    ['other operation', env => {
        env.status('enabled', 'present', { active: true });
    }, /operation is running/],
    ['pending start', env => {
        env.status('enabled', 'present', { power_pending: true });
    }, /unconfirmed/],
    ['power management off', env => {
        env.status('disabled', 'absent');
    }, /not enabled/],
    ['status unavailable', env => {
        env.window.rsmOperations.refreshStatus();
    }, /status is unavailable/],
    ['stale status', env => env.advanceTime(10001), /out of date/],
    ['KVM switching', env => env.setKvmBusy(true), /being switched/],
    ['changed configuration', env => {
        env.element('.rsm-overview-card')
            .attrs['data-revision'] = 'b'.repeat(64);
    }, /configuration changed/],
    ['overview reload', env => env.removeCard(), /being reloaded/]
]) {
    const env = openStartDialog();

    change(env);
    env.proceed();

    assert.equal(starts(env), 0);
    assert.equal(env.alerts.length, 1);
    assert.match(env.alerts[0], /^Nothing was sent\. /);
    assert.match(env.alerts[0], message);
    pass(`Refused start is explained: ${name}`);
}

{
    const env = createEnvironment();

    env.status('disabled', 'absent');
    env.setConfirmed('later');
    env.clickPower(true);
    env.setOverviewBusy(true);
    env.proceed();
    assert.equal(
        env.requests.at(-1).data.action, 'power_settings_save'
    );

    const refused = createEnvironment();

    refused.status('disabled', 'absent');
    refused.setConfirmed('later');
    refused.clickPower(true);
    refused.setConfigBusy(true);
    refused.proceed();
    assert.equal(refused.requests.at(-1).data.action, 'job_status');
    assert.match(refused.alerts[0], /being edited/);
    pass('Power setting is sent or its refusal explained');
}

{
    const pending = {
        power_pending: true,
        pending_operation: { resolvable: true, started_at: 5 }
    };
    const env = createEnvironment();

    env.status('enabled', 'present', pending);
    env.setConfirmed('later');
    env.clickResolve();
    env.setOverviewBusy(true);
    env.proceed();
    assert.equal(env.requests.at(-1).data.action, 'pending_resolve');
    assert.equal(env.requests.at(-1).data.started_at, '5');

    const refused = createEnvironment();

    refused.status('enabled', 'present', pending);
    refused.setConfirmed('later');
    refused.clickResolve();
    refused.status('enabled', 'present');
    refused.proceed();
    assert.match(refused.alerts[0], /no unconfirmed start/);
    pass('Pending resolution is sent or its refusal explained');
}

assert.equal(passed, 47);

console.log(
    `\nSUCCESS - All ${passed} power state UI tests passed`
);

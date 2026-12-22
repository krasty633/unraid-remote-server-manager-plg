'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(
    path.join(
        __dirname,
        '../source/usr/local/emhttp/plugins/remote.server.manager/assets/kvm-settings.js'
    ),
    'utf8'
);

const items = new Map();
const requests = [];
const dialogs = [];

function create() {
    const item = { text: '', value: '', props: {}, handlers: {}, children: [] };
    const api = { item };

    Object.assign(api, {
        text(value) { item.text = value; return api; },
        val(value) {
            if (value === undefined) { return item.value; }
            item.value = value;
            return api;
        },
        attr() { return api; },
        prop(name, value) { item.props[name] = value; return api; },
        addClass() { return api; },
        removeClass() { return api; },
        empty() { item.children = []; return api; },
        append(node) { item.children.push(node.item); return api; },
        on(event, handler) { item.handlers[event] = handler; return api; },
        trigger(event) { item.triggered = event; return api; }
    });

    return api;
}

function $(selector) {
    if (typeof selector === 'function') { selector(); return undefined; }
    if (selector.startsWith('<')) { return create(); }
    if (!items.has(selector)) { items.set(selector, create()); }
    return items.get(selector);
}

$.ajax = function (options) {
    const request = { data: options.data };
    request.done = callback => { request.succeed = callback; return request; };
    request.fail = callback => { request.reject = callback; return request; };
    requests.push(request);
    return request;
};

const window = {
    rsmDialog: {
        confirm: (message, accept) => dialogs.push({ message, accept })
    }
};

vm.runInNewContext(source, { window, jQuery: $, Date });

const click = id => $(id).item.handlers.click();
const submit = () => $('#rsm-kvm-settings-panel').item.handlers.submit({
    preventDefault() {}
});
const status = () => $('#rsm-kvm-settings-status').item.text;
const last = () => requests.at(-1);

click('#rsm-kvm-settings-open');
last().succeed({
    ok: true, invalid: false, url: '', user: '', has_password: false, pinned_key: ''
});
assert.equal($('#rsm-kvm-user').item.value, 'admin');
console.log('PASS 01 - Empty form opened');

$('#rsm-kvm-url').val('https://kvm');
$('#rsm-kvm-password').val('secret');
submit();
assert.equal(last().data.action, 'kvm_settings_test');
last().succeed({
    ok: true, connected: false, message: 'untrusted', certificate_changed: false,
    certificate: { pinned_key: 'PIN', fingerprint: 'AA:BB', name: 'kvm', valid_to: 1 }
});
assert.equal(requests.length, 2);
assert.match(dialogs[0].message, /AA:BB/);
console.log('PASS 02 - Untrusted certificate needs confirmation');

dialogs[0].accept();
assert.equal(last().data.action, 'kvm_settings_test');
assert.equal(last().data.pinned_key, 'PIN');
last().succeed({ ok: true, connected: true, ports: [{ id: '1.1', index: 0, name: 'NAS' }] });
assert.match($('#rsm-kvm-ports').item.children[0].text, /ID 1\.1 \| KVM Port Index 0 \| NAS/);
assert.equal(last().data.action, 'kvm_settings_save');
assert.equal(last().data.pinned_key, 'PIN');
last().succeed({ ok: true, saved: true });
assert.equal(status(), 'Saved');
assert.equal($('#rsm-kvm-password').item.value, '');
assert.equal($('#rsm-overview-refresh').item.triggered, 'click');
console.log('PASS 03 - Accepted certificate tested, then saved');

submit();
last().succeed({ ok: true, connected: false, message: 'Login failed' });
assert.equal(last().data.action, 'kvm_settings_test');
assert.match(dialogs[1].message, /Save anyway/);
console.log('PASS 04 - Failed test is not saved without confirmation');

$('#rsm-kvm-url').item.handlers.input();
click('#rsm-kvm-test');
assert.equal(last().data.pinned_key, '');
last().reject({ responseJSON: { error: 'Enter the KVM password' } });
assert.equal(status(), 'Enter the KVM password');
assert.equal($('#rsm-kvm-save').item.props.disabled, false);
console.log('PASS 05 - Changed URL drops the pinned key, errors shown');

console.log('\nSUCCESS - All 5 KVM settings UI tests passed');

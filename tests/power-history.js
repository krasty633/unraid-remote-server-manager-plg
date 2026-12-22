'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(
    path.join(
        __dirname,
        '../source/usr/local/emhttp/plugins/remote.server.manager/assets/power-history.js'
    ),
    'utf8'
);

const byId = new Map();
const requests = [];

function create() {
    const item = { text: '', children: [], props: {}, handlers: {} };

    item.api = {
        item,
        text(value) { item.text = value; return item.api; },
        attr(name, value) { item.props[name] = value; return item.api; },
        prop(name, value) { item.props[name] = value; return item.api; },
        on(event, handler) { item.handlers[event] = handler; return item.api; },
        empty() { item.children = []; return item.api; },
        append(...nodes) {
            item.children.push(...nodes.flat().map(node => node.item));
            return item.api;
        }
    };

    return item.api;
}

function $(selector) {
    if (typeof selector === 'function') {
        selector();
        return undefined;
    }

    if (selector.startsWith('<')) {
        return create();
    }

    if (!byId.has(selector)) {
        byId.set(selector, create());
    }

    return byId.get(selector);
}

$.ajax = function (options) {
    const request = { data: options.data };

    request.done = callback => { request.succeed = callback; return request; };
    request.fail = callback => { request.reject = callback; return request; };
    requests.push(request);

    return request;
};

const window = {};
vm.runInNewContext(source, { window, jQuery: $, Number, String, Date, Math, Array });

const text = id => $(id).item.text;
const rows = () => $('#rsm-history-records').item.children;

assert.equal(requests.length, 1);
assert.equal(requests[0].data.action, 'history_list');
requests[0].succeed({ ok: true, records: [], unreadable: 0 });
assert.equal(text('#rsm-history-status'), 'No power operation recorded.');
console.log('PASS 01 - Empty history');

window.rsmPowerHistory.refresh();
window.rsmPowerHistory.refresh();

const record = (name, status, duration) => ({
    record: name, action: 'server_shutdown', server_id: '<b>srv</b>', status,
    started: 1700000000, duration_seconds: duration
});

requests[2].succeed({
    ok: true,
    records: [record('new', 'completed', 3725), record('old', 'interrupted', null)],
    unreadable: 1
});
requests[1].succeed({ ok: true, records: [], unreadable: 0 });

assert.equal(rows().length, 2);
assert.deepEqual(
    rows()[0].children.slice(1, 5).map(cell => cell.text),
    ['<b>srv</b>', 'SHUTDOWN', 'COMPLETED', '01:02:05']
);
assert.equal(rows()[1].children[4].text, '--');
assert.equal(text('#rsm-history-status'), '1 unreadable record(s) skipped.');
console.log('PASS 02 - Records rendered as text, outdated response ignored');

const click = index => rows()[index].children[5].children[0].handlers.click();

click(0);
click(1);
assert.equal(requests[4].data.record, 'old');
requests[4].succeed({ ok: true, log: 'old log', log_truncated: true });
requests[3].succeed({ ok: true, log: 'new log', log_truncated: false });
assert.equal(text('#rsm-history-log'), '[Beginning of log removed]\nold log');
assert.equal($('#rsm-history-details').item.props.hidden, false);
console.log('PASS 03 - Log of the last selected record shown');

window.rsmPowerHistory.refresh();
requests.at(-1).reject({});
assert.equal(text('#rsm-history-status'), 'Power history unavailable.');
assert.equal(rows().length, 2);
console.log('PASS 04 - Failed refresh keeps the list');

const many = count => Array.from(
    { length: count },
    (_, index) => record('r' + index, 'completed', index)
);
const refreshWith = count => {
    window.rsmPowerHistory.refresh();
    requests.at(-1).succeed({ ok: true, records: many(count), unreadable: 0 });
};
const toggle = $('#rsm-history-toggle').item;

refreshWith(5);
assert.equal(rows().length, 5);
assert.equal(toggle.props.hidden, true);

refreshWith(6);
assert.equal(rows().length, 5);
assert.equal(rows()[0].children[4].text, '00:00:00');
assert.equal(toggle.props.hidden, false);
assert.equal(toggle.text, 'Show all (6)');
assert.equal(toggle.props['aria-expanded'], 'false');
console.log('PASS 05 - Only the newest five records shown');

toggle.handlers.click();
assert.equal(rows().length, 6);
assert.equal(toggle.text, 'Show less');
assert.equal(toggle.props['aria-expanded'], 'true');

refreshWith(50);
assert.equal(rows().length, 50);
assert.equal(text('#rsm-history-log'), '[Beginning of log removed]\nold log');

toggle.handlers.click();
assert.equal(rows().length, 5);
assert.equal(toggle.text, 'Show all (50)');
console.log('PASS 06 - Expanded list and open log survive a refresh');

console.log('\nSUCCESS - All 6 power history UI tests passed');

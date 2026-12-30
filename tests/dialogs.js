'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(
    path.join(
        __dirname,
        '../source/usr/local/emhttp/plugins/remote.server.manager/assets/dialogs.js'
    ),
    'utf8'
);

let passed = 0;

function pass(name) {
    passed++;
    console.log(`PASS ${String(passed).padStart(2, '0')} - ${name}`);
}

// Answers are handled after the closing animation.
let timers = [];

function runTimers() {
    timers.splice(0).forEach(callback => callback());
}

function load(window) {
    vm.runInNewContext(source, {
        window,
        setTimeout: callback => { timers.push(callback); }
    });
    return window.rsmDialog;
}

// SweetAlert 1 as shipped with Unraid: callback only on confirmation.
{
    let options = null;
    let callback = null;
    const dialog = load({ swal: (o, cb) => { options = o; callback = cb; } });
    let confirmed = 0;

    dialog.confirm('Start <b>x</b>?\nSure', () => confirmed++);

    assert.equal(options.type, 'warning');
    assert.equal(options.showCancelButton, true);
    assert.equal(options.text, 'Start &lt;b&gt;x&lt;/b&gt;?<br>Sure');
    assert.equal(confirmed, 0);

    callback();
    assert.equal(confirmed, 0);
    runTimers();
    assert.equal(confirmed, 1);
    pass('SweetAlert confirm escapes text and runs callback');

    callback(false);
    runTimers();
    assert.equal(confirmed, 1);
    pass('SweetAlert cancel does not run callback');

    dialog.alert('Failed');
    assert.equal(options.type, 'error');
    pass('SweetAlert alert');
}

// Typed confirmation: only a lowercase y.
{
    let options = null;
    let callback = null;
    let closed = 0;
    const swal = (o, cb) => { options = o; callback = cb; };
    swal.close = () => closed++;

    const dialog = load({ swal });
    let confirmed = 0;

    for (const answer of [false, '', 'N', 'Y', 'n', 'yes', ' y', true]) {
        dialog.confirmTyped('Shut down?', () => confirmed++);
        assert.equal(options.type, 'input');
        callback(answer);
        runTimers();
    }

    assert.equal(confirmed, 0);
    assert.equal(closed, 2);
    assert.equal(options.type, 'error');
    pass('SweetAlert typed confirmation refuses everything but y');

    dialog.confirmTyped('Shut down?', () => confirmed++);
    callback('y');
    assert.equal(confirmed, 0);
    runTimers();
    assert.equal(confirmed, 1);
    assert.equal(closed, 3);
    pass('SweetAlert typed confirmation accepts y');

    let answer = null;
    const fallback = load({ prompt: () => answer, alert: () => {} });

    for (answer of [null, '', 'N', 'Y']) {
        fallback.confirmTyped('Shut down?', () => confirmed++);
    }

    assert.equal(confirmed, 1);
    answer = 'y';
    fallback.confirmTyped('Shut down?', () => confirmed++);
    assert.equal(confirmed, 2);
    pass('Browser prompt fallback');
}

// Fallback to browser dialogs.
{
    let answer = false;
    let alerted = null;
    const dialog = load({
        confirm: () => answer,
        alert: (message) => { alerted = message; }
    });
    let confirmed = 0;

    dialog.confirm('Proceed?', () => confirmed++);
    assert.equal(confirmed, 0);

    answer = true;
    dialog.confirm('Proceed?', () => confirmed++);
    assert.equal(confirmed, 1);
    pass('Browser confirm fallback');

    dialog.alert('Failed');
    assert.equal(alerted, 'Failed');
    pass('Browser alert fallback');
}

console.log(`\nSUCCESS - All ${passed} dialog tests passed`);

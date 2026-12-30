(function () {
    'use strict';

    // Dialogs in the Unraid WebGUI style. Unraid ships SweetAlert 1
    // (window.swal), whose callback runs only on confirmation; without
    // it the browser dialogs are used.

    // SweetAlert closes with a fade-out that also hides a dialog opened
    // meanwhile, so the answer is handled once it has finished.
    const CLOSE_DELAY = 300;

    function hasSwal() {
        return typeof window.swal === 'function';
    }

    function toHtml(message) {
        return String(message)
            .replace(/&/g, '&amp;')
            .replace(/</g, '&lt;')
            .replace(/>/g, '&gt;')
            .replace(/"/g, '&quot;')
            .replace(/\n/g, '<br>');
    }

    window.rsmDialog = {
        // Calls onConfirm only when the user confirms.
        confirm: function (message, onConfirm, title) {
            if (!hasSwal()) {
                if (window.confirm(message)) {
                    onConfirm();
                }

                return;
            }

            window.swal({
                title: title || 'Please confirm',
                text: toHtml(message),
                html: true,
                type: 'warning',
                showCancelButton: true,
                confirmButtonText: 'Proceed',
                cancelButtonText: 'Cancel',
                closeOnConfirm: true
            }, function (isConfirm) {
                if (isConfirm !== false) {
                    setTimeout(onConfirm, CLOSE_DELAY);
                }
            });
        },

        // Asks for a typed answer. Only a lowercase "y" confirms;
        // "N", an empty answer and Cancel do nothing.
        confirmTyped: function (message, onConfirm, title) {
            const refused =
                'Nothing was sent. Only a lowercase y confirms.';

            if (!hasSwal()) {
                const answer = window.prompt(message, '');

                if (answer === 'y') {
                    onConfirm();
                } else if (answer && answer !== 'N') {
                    window.alert(refused);
                }

                return;
            }

            window.swal({
                title: title || 'Please confirm',
                text: toHtml(message),
                html: true,
                type: 'input',
                inputPlaceholder: 'y / N',
                showCancelButton: true,
                confirmButtonText: 'Ok',
                cancelButtonText: 'Cancel',
                closeOnConfirm: false
            }, function (answer) {
                if (answer === false) {
                    return;
                }

                if (answer === 'y') {
                    window.swal.close();
                    setTimeout(onConfirm, CLOSE_DELAY);
                } else if (answer === 'N' || answer === '') {
                    window.swal.close();
                } else {
                    window.rsmDialog.alert(refused);
                }
            });
        },

        alert: function (message, title) {
            if (!hasSwal()) {
                window.alert(message);
                return;
            }

            window.swal({
                title: title || 'Remote Server Manager',
                text: toHtml(message),
                html: true,
                type: 'error',
                confirmButtonText: 'Ok'
            });
        }
    };
})();

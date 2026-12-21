(function () {
    'use strict';

    // Dialogs in the Unraid WebGUI style. Unraid ships SweetAlert 1
    // (window.swal), whose callback runs only on confirmation; without
    // it the browser dialogs are used.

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
                    onConfirm();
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

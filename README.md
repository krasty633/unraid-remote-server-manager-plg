# Remote Server Manager for Unraid

![Status](https://img.shields.io/badge/status-development-orange)
![Platform](https://img.shields.io/badge/platform-Unraid-orange)
[![Tests](https://github.com/krasty633/unraid-remote-server-manager-plg/actions/workflows/tests.yml/badge.svg)](https://github.com/krasty633/unraid-remote-server-manager-plg/actions/workflows/tests.yml)

A native Unraid plugin for centralized physical server
management, KVM switching and secure remote power control.

## Overview

Remote Server Manager provides a centralized management
interface for physical servers directly within the Unraid
WebGUI.

The project focuses on hardware-level remote management
without requiring additional management agents on the
target servers.

## Features

- Centralized physical server overview
- Configurable multi-server registry
- Network reachability monitoring
- Remote server power-on
- Clean remote shutdown over SSH
- KVM port switching
- KVM connection form with connection test
- GL.iNet KVM provider integration
- Direct links to server management interfaces
- Persistent power management settings
- Independent KVM and power management operations
- Asynchronous operation execution
- Persistent history of the last 50 power operations with logs
- Syslog messages for server starts and shutdowns
- Concurrent operation protection
- Configuration validation and revision checking
- Native Unraid plugin packaging
- Configuration persistence across system reboots

## Supported Hardware

| Hardware | Status |
| --- | --- |
| GL.iNet Comet X (GL-RM4PE) | Tested |
| GL.iNet ATX Power Control | Tested |
| Other GL.iNet models | Not tested; the KVM must report switchable ports |
| Other KVM providers | Not currently supported |

## Supported Target Systems

- Unraid servers
- Linux servers
- Other physical systems with compatible KVM and ATX hardware

Target system monitoring is based on network reachability.
It does not currently include operating system, virtual
machine, container or application health monitoring.

## Architecture

The plugin consists of the following components:

| Component | Technology |
| --- | --- |
| Web Interface | Unraid WebGUI, JavaScript, CSS |
| Backend API | PHP |
| Operation Workers | Bash |
| Hardware Integration | Provider-based shell scripts |
| Persistent Configuration | JSON |
| Plugin Distribution | Native Unraid PLG and TXZ |
| Regression Testing | Bash, PHP and JavaScript |

## Safety and Security

Remote power operations are protected by multiple
validation and coordination mechanisms:

- Explicit power management enablement
- Persistent configuration validation
- Runtime safety marker
- Server registry revision validation
- Exclusive operation locks
- KVM port verification
- Network reachability checks
- Persistent pending-operation protection
- Single ATX power-on request per operation attempt
- Protection against accidental local server power control
- Typed confirmation, restricted SSH key and pinned host key
  for shutdowns; no forced power-off

KVM switching remains available independently of the
global power management setting.

These safeguards reduce operational risks but do not
replace appropriate physical and network access controls.

## Repository Structure

    config/       Configuration examples and related files
    packaging/    Native plugin build and lifecycle files
    source/       Plugin implementation
    tests/        Automated regression tests (run by GitHub
                  Actions on every push and pull request)

## Requirements

- Unraid host
- Compatible GL.iNet KVM hardware
- ATX power control hardware for remote power-on
- Network connectivity between management components

Development and validation are currently performed
on Unraid 7.4.1.

## Installation

This project is under active development and is not yet
available in Community Applications.

### Installing on Unraid

In *Plugins > Install Plugin*, enter:

    https://github.com/krasty633/unraid-remote-server-manager-plg/releases/latest/download/remote.server.manager.plg

Unraid downloads the package, checks its SHA256 and
installs it. *Check for Updates* uses the same URL. Continue
with [First setup](#first-setup).

To install offline, copy the `.txz` to
`/boot/config/plugins/remote.server.manager/` and install
the `.plg` from the flash drive. The package is only
downloaded when it is not already cached there.

Updates and removal wait for running operations. They
suspend power management while the package is replaced
and restore it from the persistent setting afterwards.

### First setup

1. Open *KVM Connection*, enter the address, user and
   password of the KVM and select *Test Connection*.
2. If the KVM uses a self-signed certificate, compare the
   fingerprint with the one your browser shows and confirm it.
   From then on only this key is accepted.
3. The test lists the KVM ports with their *Port ID* and
   *Port Index*. Select *Save*.
4. Open *Configure Servers* and add a server for each port.
   Mark the Unraid host itself as *Local Host*.
5. To start servers remotely, enable *Power Management* for
   the server and then globally under *Operation Status*.

Two-factor authentication must be off on the KVM.

### KVM credentials

The form writes
`/boot/config/plugins/remote.server.manager/secrets/credentials.conf`.
The file can also be created by hand:

    KVM_URL=https://kvm.example.lan
    KVM_USER=admin
    KVM_PASSWORD="your password"

The file is read as plain `KEY=VALUE` data and is never
executed. Quotes around a value are removed and the rest is
taken literally (no `$` expansion or `\` escapes).

By default the certificate of the KVM must be trusted by
Unraid. With the optional `KVM_PINNED_KEY=sha256//...` exactly
this public key is accepted instead. If the KVM gets a new
key, connections fail until it is confirmed in the form.

The plugin logs in once and reuses the KVM session for up
to one hour. The session token is kept in RAM only
(`/run/remote-server-manager`, readable by root).

The flash drive cannot protect files with permissions.
Do not export the `flash` share over SMB, or set it to
private, so that the password cannot be read over the
network.

### Remote shutdown

A shutdown runs `shutdown -h now` on the target over SSH. On
Unraid this stops containers, virtual machines and all storage
first. No KVM is involved. To set it up:

1. Enable SSH on the target (Unraid: *Settings > Management
   Access*).
2. Under *Configure Servers*, enable *Remote Shutdown (SSH)* for
   the server and check *SSH Port* and *Shutdown Timeout*.
   *Power Management* must also be enabled under *Operation
   Status*.
3. Open *Shutdown Setup*, copy the command and run it once as
   root on the target.
4. Select *Test* and compare the host key with the last line
   the command printed. The test shuts nothing down.

*Shut Down* on the server card then asks for a typed `y`. Only a
lowercase `y` confirms. If shares of the server are mounted on
this host, the dialog lists them.

The shutdown counts as completed when the server no longer
answers pings. If it still does after the shutdown timeout, the
operation fails with a warning. The command is not repeated and
nothing is forced. Close open terminals on the target; Unraid
waits for them.

The key is stored in `secrets/shutdown_key` next to the KVM
credentials. The entry in `authorized_keys` limits it to the
connection test and the shutdown, so it cannot open a shell. On
Unraid the entry is kept on the boot device
(`/boot/config/ssh/root/authorized_keys`). To revoke access,
delete the line ending in `remote-server-manager-shutdown`.

### Unresolved power operations

If a start cannot be confirmed (for example the server
does not answer pings within the boot timeout), the
plugin keeps a pending marker and blocks further power
operations, KVM switching and configuration changes.
Check the server, then use *Mark as resolved* next to
*Unconfirmed Start*. No power command is sent; the
marker is kept as `state/server-start.resolved.json`.

### Power history

Each server start and shutdown is saved with result, duration
and log in
`/boot/config/plugins/remote.server.manager/history/`. The
last 50 records are kept. The WebGUI lists the newest five;
*Show all* opens the rest. The history is informational: if
it cannot be written, the start still runs and a warning is
logged. If the Unraid host itself loses power during a
start, that start is missing from the history; the pending
marker described above still protects against a second one.

The steps are also sent to syslog:

    grep remote-server-manager /var/log/syslog

## Building a release

Versions are zero-padded dates such as `2026.12.22`. For a
second release on the same day use the next free date. Do not
add a letter: `upgradepkg` on Unraid takes `2026.12.22a` for
older than `2026.12.22` and skips the package.

Releases are automatic: when `VERSION` changes on `main`,
the *Release* workflow runs the tests, builds the package,
creates the tag `v<version>` and publishes a GitHub release
with the `.txz` and the `.plg`. Add a section for the new
version to `CHANGELOG.md` first; it becomes the release
notes. The workflow can also be started by hand under
*Actions > Release*; it does nothing if the tag exists.
Publish regular releases: GitHub's `latest` link, which the
plugin uses for updates, skips pre-releases.

To build locally:

    packaging/build.sh

This creates `dist/remote.server.manager.plg` and the
matching `.txz` package. Slackware's `makepkg` is used when
available, otherwise `tar` and `xz` create the same archive.

## Validation

Every push and pull request runs the regression suites,
syntax checks for PHP, Bash and JavaScript, and the UI
tests in GitHub Actions (see the badge above).

Releases are additionally tested by hand on Unraid:
plugin installation and update, physical power-on, KVM
switching and reboot persistence.

## Roadmap

- Further stability and security improvements
- Extended provider abstraction
- Improved operation auditing
- Unraid Community Applications integration

## Current Limitations

- Remote power-on is supported.
- Remote shutdown needs root access over SSH with an ed25519
  host key on the target.
- Hardware integration is currently limited to GL.iNet KVM.
- External KVM operations cannot be fully coordinated
  by the plugin.
- Community Applications distribution is pending.

## Project Status

The current version is in [VERSION](VERSION). Change it
only there; the build writes it into the package, the
WebGUI page and the plugin descriptor.

See [CHANGELOG.md](CHANGELOG.md) for release history.

## License

[MIT](LICENSE)

## Disclaimer

This software interacts with physical server hardware.
Use it only on systems you are authorized to manage.

The project is independently developed and is not
affiliated with Lime Technology or GL.iNet.

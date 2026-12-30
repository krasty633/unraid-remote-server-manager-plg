# Changelog

All notable changes to Remote Server Manager are
documented in this file.

The project is currently in its development phase.

## [2026.12.30] - 2026-12-30

### Fixed

- A confirmed start is no longer dropped silently when a
  background check happens to run. The same applies to
  *Power Management* and *Mark as resolved*.
- If a confirmed action is not possible any more, a message
  says why and that nothing was sent.
- Messages shown right after a confirmation are no longer
  hidden together with the confirmation dialog.
- A start that gives up because the KVM is busy says so in
  the log.

## [2026.12.25] - 2026-12-25

### Changed

- The power history shows the newest five entries. *Show all*
  opens the full list and *Show less* closes it again. The last
  50 operations are still kept.
- The rows of the power history are lower.
- A log opened from the power history is scrolled into view.

## [2026.12.24] - 2026-12-24

### Added

- Remote shutdown over SSH (`shutdown -h now`). It is off by
  default, enabled per server under *Configure Servers*, and
  never available for the Unraid host itself. Nothing is
  forced: if the server is still running after the shutdown
  timeout, a warning is shown.
- *Shutdown Setup*: creates an SSH key that can only test the
  connection and shut the server down, shows the command that
  installs it with a copy button, and pins the host key of
  the server.
- A shutdown is confirmed by typing a lowercase `y`. The dialog
  warns if this host has shares of the server mounted.
- Server settings *Shutdown Timeout* and *SSH Port*.
- Shutdowns appear in the power history (new *Action* column)
  and in syslog.

### Fixed

- An update that fails without changing the installed version
  no longer leaves power management disabled.

Existing server configurations stay valid; remote shutdown is
off for all of them.

## [2026.12.22] - 2026-12-22

### Added

- First setup in the WebGUI. Without a `servers.json` the
  server list is empty and can be edited; before, servers
  could only be added to an existing file.
- *KVM Connection* form for URL, user and password with a
  connection test. The test lists the KVM ports with the ID
  and index needed for the server configuration. The saved
  password is never sent to the browser.
- Self-signed KVM certificates: the form shows the
  certificate and, once confirmed, accepts exactly its public
  key (`KVM_PINNED_KEY`). No password is sent before that.

### Changed

- Versions are dates. Unraid compares plugin versions as
  text, where `0.10.0` is older than `0.9.0`.

Existing credentials and server configurations stay valid.

## [0.9.0-dev] - 2026-12-22

### Added

- Persistent power history: the last 50 server starts are kept
  on the flash drive (`history/`) and listed in the WebGUI with
  date, server, result, duration and log. Older records are
  removed automatically. History problems only cause a warning
  and never block a start.
- "Last Power Operation" is still shown after a reboot.
- Syslog messages (tag `remote-server-manager`) for each step of
  a server start, including the job ID.

## [0.8.1-dev] - 2026-12-21

### Fixed

- A start that stops before the power command no longer
  blocks further starts: the pending reservation is released
  when no ATX click was sent (server not ready, power
  management disabled, KVM port or network changed). The
  marker is still kept when the click was sent or its outcome
  is unknown, and when the state cannot be cleared safely.
- Before the click the ATX power state must read "off" five
  times in a row (about 2 s); a blinking power LED therefore
  never triggers a click. The click itself is never retried.
- The last ATX state (enabled, busy, power) is logged when
  the power command is not sent.
- Browsers load the current scripts and styles after an
  update (version suffix on asset URLs), so new buttons such
  as "Mark as resolved" appear without a hard reload.

### Added

- Release workflow: a new version in `VERSION` on `main`
  publishes tag, GitHub release, package and descriptor.
- `build.sh` works without Slackware's `makepkg` and `rsync`.

## [0.8.0-dev] - 2026-12-21

### Added

- MIT license.
- GitHub Actions workflow that runs all test suites.
- `VERSION` file as the single source of the version.

### Changed

- WebGUI uses Unraid dialogs (SweetAlert) instead of browser
  pop-ups.
- Clearer status labels: "Saved Setting", "Active Since Boot",
  "Unconfirmed Start", "OUT OF SYNC".

### Removed

- Dead code for actions that no longer exist.

## [0.7.2-dev] - 2026-12-21

### Security

- KVM credentials are parsed as `KEY=VALUE` data instead of
  being executed with `source` as root.

### Added

- WebGUI action to resolve an unconfirmed power operation,
  with server and start time shown before confirmation.
- Plugin download URL and `pluginURL` for installation and
  updates through the Unraid plugin manager.

### Fixed

- A start, KVM switch or settings change that coincided with a
  status refresh failed with "Another operation is running".
  Status requests now take a shared lock, and operations wait
  briefly (3 s for the worker lock, 15 s for the KVM lock).

### Changed

- Power, storage and pending checks live in one shared
  `scripts/preconditions.sh` instead of being repeated in the
  launcher, worker and KVM switch scripts.
- KVM sessions are cached in RAM and reused for up to one hour.
  A cached session is checked with a read-only request first;
  if the KVM rejects it, the plugin logs in again.
- Updates no longer require removing the previous version.
- Installation and removal suspend power management instead
  of failing, and are no longer blocked by a pending marker.
- Installation creates the persistent state directory.
- Outdated cached packages are removed after an update.
- Boot-time installation is no longer detected through the
  process tree.

### Documentation

- Added project README.
- Added release changelog.
- Documented installation, credentials and pending markers.

## [0.6.1-dev] - 2026-12-07

### Added

- Persistent global power management configuration.
- Explicit enable and disable controls.
- Persistent and runtime power state reporting.
- Power settings validation API.
- Command-line power settings validator.
- Power management restoration during plugin installation.
- Additional automated regression tests.

### Changed

- Decoupled KVM switching from power management.
- Decoupled server registry editing from power management.
- Extended validation before remote power-on.
- Improved handling of inconsistent power settings.
- Improved plugin lifecycle validation.

### Security

- Added persistent configuration checks at multiple
  power operation checkpoints.
- Preserved pending-operation protection.
- Improved fail-closed behavior when power settings
  cannot be validated.

### Validation

- 21 regression test suites passed.
- Physical remote power-on verified.
- KVM switching verified with power management disabled.
- Native plugin installation verified.
- Persistent power settings verified after reboot.
- Release backup and Git bundle restore verified.

## [0.6.0-dev] - 2026-12-06

### Changed

- Removed legacy server control implementation.
- Consolidated remote power-on operations.
- Improved storage-independent plugin operation.
- Improved server registry and operation coordination.
- Strengthened pending-operation validation.
- Improved native plugin installation and removal.

### Removed

- Legacy remote shutdown implementation.
- Legacy controller dependencies.

### Validation

- Native plugin installation verified.
- Physical remote power-on verified.
- Operation locking verified.
- Reboot persistence verified.
- Release backup and Git bundle restore verified.

## Earlier Development Releases

The original development history is preserved in Git.

| Version |
| --- |
| v0.5.1-dev |
| v0.4.0-dev |
| v0.3.0-dev |
| v0.2.0-dev |
| v0.1.4-dev |
| v0.1.3-dev |
| v0.1.1-dev |
| v0.1.0-dev |

Detailed changes for these versions can be inspected
through their corresponding Git tags and commit history.

# Remote Server Manager for Unraid

![Version](https://img.shields.io/badge/version-0.6.1--dev-blue)
![Status](https://img.shields.io/badge/status-development-orange)
![Platform](https://img.shields.io/badge/platform-Unraid-orange)
![Tests](https://img.shields.io/badge/regression%20suites-21%20passed-brightgreen)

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
- KVM port switching
- GL.iNet KVM provider integration
- Direct links to server management interfaces
- Persistent power management settings
- Independent KVM and power management operations
- Asynchronous operation execution
- Operation history and status reporting
- Concurrent operation protection
- Configuration validation and revision checking
- Native Unraid plugin packaging
- Configuration persistence across system reboots

## Supported Hardware

| Hardware | Status |
| --- | --- |
| GL.iNet Comet X (GL-RM4PE) | Tested |
| GL.iNet ATX Power Control | Tested |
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

KVM switching remains available independently of the
global power management setting.

These safeguards reduce operational risks but do not
replace appropriate physical and network access controls.

## Repository Structure

    config/       Configuration examples and related files
    packaging/    Native plugin build and lifecycle files
    source/       Plugin implementation
    tests/        Automated regression tests

## Requirements

- Unraid host
- Compatible GL.iNet KVM hardware
- ATX power control hardware for remote power-on
- Network connectivity between management components

Development and validation are currently performed
on Unraid 7.4.1.

## Installation

This project is currently under active development.

Public installation packages and Community Applications
distribution are not yet available.

## Validation

The v0.6.1-dev release has been validated through:

- 21 automated regression test suites
- PHP, Bash and JavaScript syntax validation
- Native plugin installation
- Physical server power-on testing
- KVM switching testing
- Reboot persistence testing
- Package integrity verification
- Git repository integrity verification
- Gitleaks source and history scanning

## Roadmap

- Further stability and security improvements
- Extended provider abstraction
- Improved operation auditing
- Automated build and release workflows
- Public plugin distribution
- Unraid Community Applications integration

## Current Limitations

- Remote power-on is supported.
- Graceful remote shutdown is not implemented.
- Hardware integration is currently limited to GL.iNet KVM.
- External KVM operations cannot be fully coordinated
  by the plugin.
- Public installation and update distribution are pending.

## Project Status

Current development release: **v0.6.1-dev**

See [CHANGELOG.md](CHANGELOG.md) for release history.

## License

A project license has not yet been selected.

## Disclaimer

This software interacts with physical server hardware.
Use it only on systems you are authorized to manage.

The project is independently developed and is not
affiliated with Lime Technology or GL.iNet.

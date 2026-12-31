# Security Policy

## Supported versions

Darth Shell is pre-release software in active development (milestone M0). No stable release is supported yet; security fixes target the `main` branch only.

| Version | Supported |
|---|---|
| `main` (unreleased) | Yes (best effort) |

## Reporting a vulnerability

Please do **not** open a public issue for security problems. Report them privately through [GitHub Security Advisories](https://github.com/AtokTajuddin/Darth-Shell/security/advisories/new) for this repository. Include:

- a description of the issue and its impact;
- steps to reproduce or a proof of concept;
- affected commit or version and the compositor/session context (e.g. mango 0.19.23, Wayland);
- any suggested mitigation.

You can expect an acknowledgement within a few days. Valid reports will be fixed on `main` and credited unless you prefer otherwise.

## Scope

In scope:

- the `darth` process: Wayland client handling, `wl_shm` buffer handling, layer-shell surfaces;
- parsers of external input: `mmsg` watch output (adapter), config files (`config.zon`, `palette.json`), `.desktop` entries (launcher), notification markup;
- privileged or user-facing services the shell integrates with: polkit agent modal, session lock (`ext-session-lock` + PAM), D-Bus providers (NetworkManager, BlueZ, PipeWire, UPower, login1);
- the test harness scripts in `tests/` and `scripts/`.

Out of scope:

- vulnerabilities in the compositor (`mango`), kernel, drivers, or third-party apps;
- XWayland/X11 behaviour (not handled by the shell);
- physical access attacks or compromised local accounts.

## Handling of secrets

Never include real credentials, Wi-Fi passphrases, tokens, or personal data in issues, pull requests, or logs. Redact before sharing.

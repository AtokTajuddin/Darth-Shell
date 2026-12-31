# ADR-0001 — Target: Wayland layer-shell, mango-first, adapter boundary

Status: Accepted (2026-12-31)

## Context
The owner runs mango 0.19.23 (dwl + SceneFX) with DMS/Quickshell as the daily shell. Options offered: (A) mango-only native Zig, (B) Quickshell prototype then port, (C) generic core + adapter from the start. The owner chose A with C's discipline.

## Decision
The shell is written natively in Zig for Wayland. All compositor interaction for **window/workspace state** goes through a single `adapters/` module (first implementation: mango via `mmsg`). The core (bar, popup, notifications, tray, OSD) only uses standard Wayland protocols (`zwlr_layer_shell_v1`, `wl_shm`, `wl_seat`, D-Bus). XWayland is not touched by the shell.

## Rejected alternatives
- **B (Quickshell lab → port)**: the UI is written twice; QML RAM/smoothness numbers are not the final target; the QML runtime remains heavy.
- **Full C (multi-compositor from day 1)**: initial work balloons for an untested abstraction.
- **X11**: abandoned; not a solution to the application problem; modern features (fractional scale, VRR/HDR) are missing.

## Consequences
- Positive: fast iteration in the current session; clear adapter boundary; the core is not locked to mango.
- Negative: support for other compositors requires adding an adapter + test; mango IPC changes shift the adapter.

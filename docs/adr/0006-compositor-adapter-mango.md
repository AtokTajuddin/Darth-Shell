# ADR-0006 — Compositor adapter: mango via mmsg

Status: Accepted (2026-12-31)

## Context
mango 0.19.23 provides `mmsg` (socket `$XDG_RUNTIME_DIR/mango-<pid>.sock`): query `get ...`, stream `watch all-tags | focusing-client | all-clients | all-monitors | last_open_surface ...`, and `dispatch <func>,<arg>`. DMS runs on top of it, so layer-shell + ext-session-lock protocol support is proven.

## Decision
The mango adapter implementation uses **`mmsg` as a child process**:
- Streams for events: `watch all-tags`, `watch focusing-client`, `watch all-clients`, `watch all-monitors`.
- Actions: `mmsg dispatch view,<tag>`, `mmsg dispatch focusclient,...`, etc. (final list verified during implementation).
- Output is parsed as JSON lines; unknown fields are ignored; real output fixtures are stored in `tests/fixtures/`.

## Rejected alternatives
- Talking directly to mango's Unix socket: slightly faster, but the internal format is unstable and undocumented.
- mango C library: not available as a public API.

## Consequences
Event latency = pipe latency (sub-millisecond); if `mmsg` changes, only `adapters/mango.zig` + fixtures need changing. The core knows nothing about mango.

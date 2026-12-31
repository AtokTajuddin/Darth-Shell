# ADR-0004 — Process model, event loop, and memory discipline

Status: Accepted (2026-12-31)

## Context
Targets: idle RSS ≤ 40 MB (stretch ≤ 28 MB), 24-hour drift ≤ ±5%, idle without wakeups, animation p95 ≤ 8 ms.

## Decision
- **Single process, single thread**, `poll()` event loop over all fds (Wayland, sd-bus, PipeWire, adapter pipe, timerfd, signalfd).
- **Damage-driven rendering**: a frame only when state changes/an animation ticker runs; idle → `poll` timeout -1.
- **No allocation in the render path**: per-frame arena + fixed capacity for all collections; caches are bounded (glyph atlas, icons, notification history, clipboard).
- **Adapter = child process** (`mmsg watch`), crash → restart with backoff.
- **Config reload** via inotify without restarting the process.

## Rejected alternatives
- Multi-process (bar separate from services): communication + total RSS is larger.
- Thread pool for font raster: foreign data into the event loop; synchronization complexity is not worth it.

## Consequences
All callbacks must be non-blocking and fast; heavy work (scanning .desktop, text shaping) is done once then cached. Performance measurement becomes part of the definition of done for every milestone.

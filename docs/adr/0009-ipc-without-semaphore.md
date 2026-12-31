# ADR-0009 — Event-driven IPC without semaphores; eventfd only if worker threads exist

Status: Accepted (2026-12-31)

## Context
The owner asked whether handling IPC (compositor/adapter/D-Bus/PipeWire) needs to use **semaphores** to stay fast. Darth Shell's IPC sources: Wayland (`wl_display`), mango adapter (`mmsg watch` child pipe), D-Bus via sd-bus (NetworkManager, BlueZ, notifications, MPRIS, UPower, logind, polkit), PipeWire (audio), timerfd (animation/clock), signalfd (SIGCHLD/SIGTERM).

## Decision
- **Semaphore/mutex is not an IPC mechanism**; it is an inter-thread synchronization primitive. Darth Shell is single-threaded, so there are no locks/semaphores on the data path.
- All IPC is **non-blocking fds** multiplexed with **`epoll`** (`epoll_create1` + `epoll_ctl` once per fd + `epoll_wait`). Level-triggered (default) is sufficient: each ready fd is drained until EAGAIN. epoll is chosen over `poll()` because the fd count will grow (4 mango adapter pipes, sd-bus fds, PipeWire, timerfd, signalfd, polkit) and `epoll_wait` only returns ready fds — per-wakeup cost does not grow with the fd count.
- Loop iteration pattern: drain each fd until EAGAIN → update cached state → mark dirty; render is scheduled via `wl_surface.frame` so at most one frame per vblank (16.6 ms @60Hz).
- **D-Bus is always async** (`sd_bus_call_async`/`sd_bus_send`, pending replies handled by callback); no blocking calls in the main loop.
- **Child adapter** (`mmsg watch`): stdout pipe, incremental JSON line parser; rapid events are coalesced — only the last value is used before render (e.g. 10 consecutive tag changes = 1 render).
- Per-iteration processing order: (1) Wayland events (frame callback, input), (2) adapter events, (3) D-Bus/PipeWire, (4) timers; render is scheduled at the end if dirty.
- If **worker threads** are added later (large image/icon decode): lock-free SPSC ring buffer + `eventfd` to wake the loop, join via atomic flag. POSIX semaphores remain unused.
- Measurable targets: event → frame ≤ 1 frame (p95 ≤ 16.6 ms); adapter event → bar pill change ≤ 50 ms p95; idle wakeups = 0.

## Rejected alternatives
- Per-message semaphore: unnecessary syscall + blocking without threads; adds complexity with no benefit.
- Periodic polling queue (e.g. check `mmsg` every 100 ms): wasteful wakeups and adds latency/idle CPU.
- `poll()`/`select()`: O(n) scan per wakeup; sufficient for < 10 fds, but epoll is just as simple (one thin libc shim) and does not need rewriting as fds grow.
- Synchronous / blocking D-Bus read: freezes the UI when NetworkManager/BlueZ is slow.
- Full multi-threading: synchronization complexity + rising RSS, violating the memory target.

## Consequences
All providers and adapters must be non-blocking and their callbacks fast (heavy work is cached or chunked). Latency is measured with monotonic timestamps in integration tests; the trade-off is accepted: with one event loop, a single slow operation must be prevented by code discipline, not isolated by locks.

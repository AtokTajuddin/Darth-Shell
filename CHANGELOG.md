# Changelog

All notable changes to Darth Shell are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html) once it reaches 1.0.0. Until then, milestones (M0 - M5) track progress.

## [Unreleased]

### Added

- **M0 foundation**
  - Zig 0.17.1 build with `wayland-scanner` codegen from vendored `wayland.xml`, `xdg-shell.xml`, and `wlr-layer-shell-unstable-v1.xml`.
  - Thin C shim (`src/wl/shim.c`) over generated protocol headers, with Zig `extern` declarations (Zig 0.17 has no `@cImport`).
  - Wayland client: registry, bindings for `wl_compositor`, `wl_shm`, `wl_output`, `zwlr_layer_shell_v1`, and `darth --probe`.
  - `wl_shm` buffers and a pixman-based renderer for rounded rectangles with analytic anti-aliasing.
  - Floating glass bar: three islands (left/center/right), 36 px height, 14 px margins, 13 px radius, 1 px hairline, premultiplied ARGB8888.
  - Layer-shell surface per output: layer TOP, anchor TOP/LEFT/RIGHT, exclusive zone 0, keyboard interactivity none, namespace `darth`.
  - epoll event loop with `signalfd` for clean SIGTERM/SIGINT shutdown.
  - Design documentation: PRD, TRD, ADRs 0001-0009, and Quiet Glass mockups.
  - Isolated test harness: `tests/virtual_session.sh` (headless mango), `tests/idle_check.sh`, `tests/clean_exit.sh`, `tests/probe.sh`, `scripts/soak.sh`.
  - Project documentation: README with screenshots, CONTRIBUTING, CODE_OF_CONDUCT, SECURITY, issue/PR templates, CI workflow, and commit-msg hook.

### Fixed

- Colors are premultiplied before being passed to pixman solid fills.
- Removed per-frame heap allocations from the render path.
- Buffer busy state and double buffering gate commits; frame callbacks drive redraws.

### Changed

- Event loop uses `epoll` (`epoll_create1`/`epoll_ctl`/`epoll_wait`, level-triggered) instead of `poll()`.

[Unreleased]: https://github.com/AtokTajuddin/Darth-Shell/commits/main

# Changelog

All notable changes to Darth Shell are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html) once it reaches 1.0.0. Until then, milestones (M0 - M5) track progress.

## [Unreleased]

### Added

- **M3 launcher and OSD**
  - XDG desktop application index (recursive `.desktop` scan, Hidden/NoDisplay/Type filtering, field-code cleaning, bounded 512-entry store) with direct `fork`/`execvp` launch and ranked search (`prefix` before `substring`).
  - Keyboard-first launcher overlay (`darth-launcher`, full output minus bar, dim backdrop, glass search/results cards): type to filter, Up/Down to move, Enter to run, Esc or click-outside to close, click a row to run.
  - `darth toggle launcher` control command and CLI.
  - Volume OSD overlay (`darth-osd`, click-through, bottom center pill): speaker/muted/brightness icons, accent fill track, percentage or Muted/Unavailable label, auto-hide after 1.5 s.
  - Native PipeWire default-sink volume stepping (`darth_audio_step`) and mute toggling (`darth_audio_toggle_mute`); CLI `darth volume up|down|mute` and preview `darth osd volume <0-100>`.
- **M2 dashboard and control**
  - Interactive overlay dashboard panel (`darth-panel`, layer OVERLAY): clock/date, quick tiles, volume bar, monthly calendar with prev/next navigation, live CPU/RAM/disk/network stats, notifications list with DND and dismiss.
  - Notification daemon implementing `org.freedesktop.Notifications` over sd-bus (Notify, CloseNotification, GetCapabilities, GetServerInformation, NotificationClosed/ActionInvoked signals, replaces_id, urgency, actions, expiry, DND) with bounded storage (64 entries).
  - System stats sampler (`/proc/stat`, `/proc/meminfo`, `statvfs`, `/proc/net/dev`) sampled on a dedicated 1 s timer only while the dashboard is open.
  - Control socket `$XDG_RUNTIME_DIR/darth.sock` and CLI: `darth toggle dashboard`, `darth dnd toggle`, `darth close`, `darth reload`, `darth quit`.
  - `~/.config/darth/config.zon` + optional `palette.json` with defaults, warnings and reload.
  - Pointer and xkbcommon keyboard input for the panel (Esc closes, Left/Right change month).
- **M1 bar**
  - Live MangoWC workspaces and focused window title via `mmsg watch`, clickable tags, clock/date, PipeWire volume, NetworkManager/Bluetooth/UPower status.
  - FreeType/HarfBuzz text rendering with a fixed 256-entry glyph cache; double-buffered shm frames with safe resize and output hotplug handling; bar reserves space for tiled windows.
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

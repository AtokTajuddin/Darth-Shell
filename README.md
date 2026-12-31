<div align="center">

# Darth Shell

**"Where the beauty meets scarcity"**

*A native Wayland desktop shell written from scratch in Zig — quiet glass islands, materially light, memory-stable by construction.*

[![License: MIT](https://img.shields.io/badge/license-MIT-c9b8ff.svg)](LICENSE)
[![Zig 0.17.1](https://img.shields.io/badge/zig-0.17.1-f7a41d.svg)](https://ziglang.org/download/)
[![Wayland](https://img.shields.io/badge/wayland-layer--shell-1a7fb5.svg)](https://wayland.freedesktop.org/)
[![Milestone: M3](https://img.shields.io/badge/milestone-M3%20launcher%20%2B%20OSD-8b5cf6.svg)](#roadmap)

[Overview](#overview) · [Screenshots](#screenshots) · [Roadmap](#roadmap) · [Build](#build-from-source) · [Documentation](#documentation) · [Contributing](CONTRIBUTING.md)

</div>

---

## Overview

Darth Shell is a desktop shell for Wayland compositors (starting with **mango 0.19.23**), written in **Zig 0.17.1** with no Qt/QML, GTK, GLib, or EGL dependency. It is a single process on a single thread: an **epoll** event loop drives layer-shell surfaces rendered with **pixman** into **`wl_shm`** buffers, while all compositor-specific state (workspaces, focused window) sits behind a thin adapter boundary (`mmsg` IPC for mango).

The slogan is the design rule: hardware limits are the material, not a grievance. No GPU path, tight memory budgets (idle RSS <= 40 MB, 24 h drift <= +/-5%), zero wake-ups while idle, and sub-frame input latency shape every decision in the [TRD](docs/TRD.md) and [ADRs](docs/adr/).

The visual language is **Quiet Glass**: floating dark-glass islands, a 1 px hairline, 13 px radius, lavender accent from the wallpaper palette, and short 180/140 ms ease-out motion.

## Screenshots

> The frames below are the **design reference mockups** ([mockups/desktop.html](mockups/desktop.html)) for the target look. The first image is a real render from the headless test session during milestone M0.

### Real render — M0 headless virtual session

![M0 bar rendered in headless mango session](docs/screenshots/00-m0-headless-session.png)

*Bar surface (three glass islands, 36 px, 14 px margins, radius 13) captured with `grim` inside an isolated `WLR_BACKENDS=headless` mango session.*

### Design reference — Quiet Glass

| Desktop: bar + dock | Dashboard (DMS x Caelestia) |
|---|---|
| ![Desktop](docs/screenshots/01-desktop.png) | ![Dashboard](docs/screenshots/02-dashboard.png) |
| **Launcher** | **Toast + OSD** |
| ![Launcher](docs/screenshots/03-launcher.png) | ![Toast and OSD](docs/screenshots/04-toast-osd.png) |
| **Settings — Appearance (Shell)** | **Settings — Network (System)** |
| ![Settings appearance](docs/screenshots/05-settings-appearance.png) | ![Settings network](docs/screenshots/06-settings-network.png) |

## Roadmap

| Milestone | Scope | Status |
|---|---|---|
| **M0** Foundation | Zig 0.17.1 toolchain, vendored Wayland protocols + scanner codegen, layer-shell bar with three glass islands, epoll loop + signalfd, virtual headless test harness | Done |
| **M1** Bar | pixman/FreeType/HarfBuzz text, mango adapter (`mmsg watch`), tag pills, focused window title, clock, status indicators, bounded glyph cache | Done |
| **M2** Dashboard | Interactive overlay panel: quick tiles, volume bar, calendar with month navigation, live CPU/RAM/disk/network stats, notifications daemon (`org.freedesktop.Notifications`) with DND and dismiss; control socket + CLI and `config.zon` + `palette.json` | Done |
| **M3** Launcher + OSD | `.desktop` XDG index and direct fork/exec launch, keyboard-first launcher overlay, volume OSD + PipeWire volume/mute controls | Done |
| **M4** System integration | Dock with running indicators, SNI tray, MPRIS media, brightness OSD, session lock (`ext-session-lock` + PAM), clipboard history, HiDPI/multi-monitor polish, 24 h soak | Planned |
| **M5** Settings (Shell + OS) | Full DMS-style settings panel: Shell pages (Appearance, Bar, Dashboard, Dock, Notifications, Launcher, OSD & Media, Lock screen, Shortcuts, About) and System pages (Display, Network, Bluetooth, Audio, Power, Theme & Fonts, Keyboard, Default apps, Session) backed by D-Bus/PipeWire providers | Planned |

Detailed feature scope lives in the [PRD](docs/PRD.md); architecture, protocols and performance budgets in the [TRD](docs/TRD.md).

## Build from source

Requirements:

- Linux with a Wayland compositor supporting `zwlr_layer_shell_v1` (tested on **mango 0.19.23**)
- **Zig 0.17.1** ([download](https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz), sha256 `3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a`)
- Build libraries: `wayland` (for `wayland-scanner` and `libwayland-client`), `pixman-1`, `freetype2`, `harfbuzz`, `fontconfig`, `libsystemd`, and `libpipewire-0.3`
- Runtime: a system sans-serif font and `mmsg` on PATH for MangoWC integration. Fontconfig prefers Inter.

The bar shows the focused window title and tags per output, plus the local time and date. Click a tag on the focused monitor to switch workspaces. The bar reserves space above tiled windows. Device indicators appear when their providers are available. Audio uses the default PipeWire sink, network uses NetworkManager, Bluetooth uses BlueZ's `hci0`, and battery information uses UPower with a startup fallback to Linux sysfs.

```sh
zig build          # produces zig-out/bin/darth
zig build test     # unit tests
./zig-out/bin/darth --version
./zig-out/bin/darth --probe     # prints compositor/shm/layer_shell/outputs
zig build          # then run: ./zig-out/bin/darth
```

### Testing (isolated virtual session)

Live tests **must never run on the primary desktop session**. Use the headless harness, which starts a private `mango` (`WLR_BACKENDS=headless`), its own `XDG_RUNTIME_DIR`, and isolates `MANGO_INSTANCE_SIGNATURE`:

```sh
./tests/virtual_session.sh ./zig-out/bin/darth --probe
./tests/idle_check.sh ./zig-out/bin/darth     # epoll_wait <= 10 in 3 s idle
./tests/clean_exit.sh ./zig-out/bin/darth     # SIGTERM -> exit 0, layer "darth" present
./scripts/soak.sh <pid> 60 1 /tmp/darth-soak.csv
```

## Daily usage

Run `darth` inside a mango session (it also autostarts simply by adding it to the compositor startup commands). The shell listens on `$XDG_RUNTIME_DIR/darth.sock` and ships a small CLI for compositor keybindings:

```sh
darth toggle dashboard     # open/close the dashboard panel (Esc or "darth close" closes it)
darth toggle launcher      # open/close the keyboard-first app launcher (type to filter, Enter to run, Esc to close)
darth volume up            # raise default PipeWire sink volume by 5% and show the OSD
darth volume down          # lower volume by 5% and show the OSD
darth volume mute          # toggle mute and show the OSD
darth osd volume 65        # preview the volume OSD at 65%
darth dnd toggle           # toggle Do Not Disturb for notifications
darth reload               # re-read ~/.config/darth/config.zon and palette.json
darth quit                 # stop the running shell cleanly
```

Example mango bindings:

```
bind=SUPER,d,spawn,darth toggle dashboard
bind=ALT,space,spawn,darth toggle launcher
bind=XF86AudioRaiseVolume,0,spawn,darth volume up
bind=XF86AudioLowerVolume,0,spawn,darth volume down
bind=XF86AudioMute,0,spawn,darth volume mute
bind=SUPER,n,spawn,darth dnd toggle
```

Configuration lives in `~/.config/darth/config.zon` (Zig Object Notation; all fields optional — `dashboard_width`, `dashboard_height`, `dnd`, `accent = "#c9b8ff"`) and an optional `~/.config/darth/palette.json` (`{"accent":"#RRGGBB"}`), which overrides the accent color. Malformed files fall back to defaults with a warning on stderr.

The dashboard panel shows clock and date, quick tiles, a volume bar, a monthly calendar (Left/Right arrows change months), live CPU/RAM/disk/network statistics sampled every second while the panel is open, and the notification list with DND and dismiss buttons. Clicking a tag on the bar switches workspaces on the focused monitor.

The launcher scans `.desktop` entries from the XDG application directories, ranks case-insensitive prefix matches before substring matches, and launches the selected entry directly with `fork`/`execvp` (no shell). The volume OSD is a click-through overlay pill that appears on volume changes and hides itself after 1.5 s; PipeWire volume and mute are changed natively via `pw_node_set_param`.

## Repository layout

```
darth-shell/
  build.zig, build.zig.zon   Zig 0.17.1 build + wayland-scanner codegen
  protocols/                 vendored wayland.xml, xdg-shell.xml, wlr-layer-shell-unstable-v1.xml
  src/
    main.zig                 entry point, --version, --probe, bar setup
    wl/                      protocols.zig (externs), client.zig (registry/globals), shm.zig, shim.c
    adapters/                MangoWC monitor stream and tag actions
    services/                clock, device status and PipeWire audio
    render/                  rounded rectangles, pixman and shaped text
    shell/                   bar layout, glass panels and live content
  docs/                      PRD, TRD, ADR 0001-0009, screenshots
  mockups/                   desktop.html + desktop.png (design reference)
  tests/                     virtual_session.sh, probe.sh, idle_check.sh, clean_exit.sh
  scripts/                   soak.sh
  .githooks/                 commit-msg (Conventional Commits, no AI co-author trailers)
```

## Documentation

| Document | Purpose |
|---|---|
| [PRD](docs/PRD.md) | Problem, goals, success metrics, feature scope, UX requirements, acceptance criteria |
| [TRD](docs/TRD.md) | Architecture, stack, protocols, event loop, memory discipline, testing |
| [ADRs](docs/adr/) | Accepted decisions: scope, renderer, toolchain, process model, config, adapters, settings, OS providers, IPC (no semaphore) |
| [Mockups](mockups/desktop.html) | Interactive HTML source of the design reference |

## Contributing

Issues and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first: commits follow **Conventional Commits**, `Co-Authored-By` / AI attribution trailers are **not allowed**, and all live tests run inside `tests/virtual_session.sh`. See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md) and [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE) (c) 2026 Atha Tajuddin.

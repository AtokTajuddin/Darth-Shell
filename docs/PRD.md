# PRD — Darth Shell: Wayland-native Zig desktop shell (mango-first)

Status: Draft for review · Date: 2026-12-31 · Owner: m00nspectre
Product name: **Darth Shell** · binary: `darth` · repo: `darth-shell` · config: `~/.config/darth/`
Slogan: **"Where the beauty meets scarcity"** — do not use hardware limitations as an excuse; constraint is design material (tight RAM, no GPU, no heavy runtime are precisely what shape this aesthetic).

## 1. Summary
A Wayland desktop shell written from scratch in **Zig** for the **mango 0.19.23** session, replacing DMS (Quickshell/QML) as the daily shell. Architecture: the core uses standard Wayland protocols, everything mango-specific is isolated in a single adapter module. Main focus: precise UI/UX, smooth animations, low and stable RAM.

## 2. Problem
- DMS/Quickshell works, but carries a Qt6/QML runtime: large and fluctuating RSS, so memory is hard to predict.
- The desired visual details are hard to control fully without writing our own shell.
- Want full ownership of the shell and to learn Zig + Wayland.

## 3. Goals and success metrics

| Metric | Target | Measurement method |
|---|---|---|
| Replacing DMS in the daily mango session | All v0.3 Must modules run without DMS/Quickshell | Manual session test |
| Idle RSS (bar + all services) | ≤ 40 MB (stretch ≤ 28 MB) | `VmRSS` in /proc after 5 minutes idle |
| Memory stability | 24 hours: drift ≤ ±5% and ≤ 3 MB | Soak test, 60s sampling |
| Idle CPU | 0 wakeups without events; CPU ≈ 0% | `strace -c -e poll` / perf 10s |
| Popup open latency | ≤ 50 ms to first frame | Frame callback timestamp |
| Animation budget | p95 frame ≤ 8 ms at 1920×1200@60 | Frame callback delta |
| Start time | ≤ 150 ms until the bar is mapped | Monotonic log |
| UI quality | Consistent tokens, HiDPI 1.0/1.25/1.5/2.0, multi-monitor | Visual review + checklist |

## 4. Non-goals (v1)
- Not a compositor/WM; not XWayland (compositor's concern); not X11.
- Multi-compositor runtime: the core is ready, but only the mango adapter is tested.
- No plugin/scripting runtime, GUI settings app, or multi-user lock screen.
- No Qt/QML, GTK, EGL/GLES, or glib dependency on the production path.

## 5. Users and scenarios
Single user (the owner): daily work sessions + meetings (Zoom/Discord), laptop + external monitor, HiDPI.

Main scenarios: login → bar + dock appear; switch tags; open control center; incoming notification; media control; launcher; volume/brightness OSD; lock.

## 6. Feature scope

| Module | Priority | Summary |
|---|---|---|
| Bar | Must (v0.1) | Per-output: tag pills, focused window title, clock+date, volume/battery/network/wifi/bt indicators, clock |
| Dashboard (DMS × Caelestia) | Must (v0.1) | One integrated panel: quick tiles, volume & brightness sliders, media card, monthly calendar, system stats (CPU/RAM/disk/net), integrated notifications + DND |
| Notifications | Must (v0.1) | `org.freedesktop.Notifications` server, history, DND, actions |
| Launcher | Must (v0.2) | Search applications (.desktop XDG), keyboard-first, launch without a shell |
| OSD | Must (v0.2) | Volume, brightness, caps/layout, DND indicator |
| Tray (SNI) | Should (v0.2) | StatusNotifierWatcher + items + menu |
| Media (MPRIS) | Should (v0.2) | Media card in bar & control center |
| Dock | Should (v0.2) | Pinned + running apps, indicator, minimize/activate |
| Lock screen | Should (v0.3) | `ext-session-lock-v1` + PAM |
| Settings (Shell + OS) | Must (v0.2) | One integrated DMS-style panel. **Shell**: Appearance, Bar, Dashboard, Dock, Notifications, Launcher, OSD & Media, Lock screen, Shortcuts, About. **System (OS)**: Display, Network, Bluetooth, Audio, Power, Theme & Fonts, Keyboard, Default apps, Session. Sidebar with 2 groups + Ctrl+K search; every `config.zon` field is editable; live apply without restart |
| Theme/palette | Should (v0.3) | Read JSON palette (matugen / kde-material-you-colors), hot reload |
| Clipboard history | Could (v0.3) | Limited history via wl_data_device |
| OSD wallpaper/screenshot | Could | Via portal, not core |

## 7. UX requirements
- **"Quiet Glass" visual language**: the bar floats as a dark glass island above the wallpaper; blur is provided by the compositor (mango `blur_layer`), the shell only does alpha + 1px hairline. Lavender accent follows the wallpaper palette.
- **Tokens**: island radius 13, panel 24, tile 14, dock 24; 4/8px grid; bar height 36; hairline `rgba(255,255,255,.10)`; primary text `#EEF0F6`, secondary 62%, tertiary 40%; text contrast ≥ 4.5:1.
- **Motion**: enter 180 ms, exit 140 ms, `cubic-bezier(.2,.8,.2,1)`; popup scale 0.96→1 + fade; active pill expands; tag switching **without animation** (must feel instant); `prefers-reduced-motion` / config option = disable animations.
- **Input**: keyboard-first (launcher, popup navigation with arrows, Esc closes), pointer, scroll on slider/volume; 2px accent focus ring; click target ≥ 28px.
- **Integrated Dashboard (DMS × Caelestia)**: notifications, calendar, media, quick tiles, sliders, and system stats in one two-column panel (760px): left column controls, right column calendar + stats + notifications. Local calendar from the system date; DND toggle in the notifications header.
- **Settings (Shell + OS, DMS style)**: centered overlay panel (1180×760) with a two-group sidebar + search (Ctrl+K), scrollable content per section, changes applied live without restart, "Reset section" button; full keyboard navigation (↑↓ sidebar, Tab between controls, Esc closes); shortcut `Super+,` / `darth settings`.
  - **Shell**: Appearance, Bar, Dashboard, Dock, Notifications, Launcher, OSD & Media, Lock screen, Shortcuts, About.
  - **System (OS)**: Display (mode/scale/arrangement/VRR via adapter, night light), Network (Wi-Fi scan/connect/forget via NetworkManager), Bluetooth (scan/pair/connect/forget via BlueZ), Audio (default sink/source, volume, mute, per-app via PipeWire/WirePlumber), Power (power profile, brightness, idle/sleep), Theme & Fonts (GTK/Qt/icon/cursor/font, color-scheme, wallpaper, palette), Keyboard (layout/variant/repeat via adapter), Default apps (mimeapps.list), Session (logout/reboot/shutdown/poweroff via logind).
  - Privileged operations use **polkit**; the authentication prompt appears as a Darth Shell modal (built-in polkit agent), falling back to the system agent. Errors/loading are always shown inline on the relevant page.
- **Multi-monitor & HiDPI**: bar per output; the primary output can host popups; 1.25/1.5 scale must be crisp (fractional scale + viewport, not bitmap stretch).

## 8. Acceptance criteria
- v0.1: the bar appears on all outputs, tags stay in sync with mango within < 100 ms after a `mmsg watch all-tags` event; control center popup opens/closes < 50 ms; notifications from `notify-send` appear and can be dismissed; idle RSS ≤ 40 MB; 0 wakeups without events.
- v0.2: the launcher finds all .desktop entries and can launch them without an intermediate shell; SNI tray shows items & menu; volume OSD follows `wpctl`/PipeWire changes.
- Settings (Shell): every field in `config.zon` has a control in the Settings panel (enforced by a schema completeness test); changes appear < 1 frame without restart; search finds every page/control; config is written atomically (tmp + rename) and reloads cleanly.
- Settings (OS): Network — the Wi-Fi network list appears, connect/disconnect/forget work via NetworkManager; Bluetooth — scan, pair, connect, forget via BlueZ; Audio — changing the default sink/source & volume takes effect immediately; Power — switching power profile and brightness takes effect; Display — change mode/scale/arrangement via the adapter (as supported by mango); Theme & Fonts — change GTK/Qt/icon/cursor/font, color-scheme, wallpaper is reflected in apps; Keyboard — change layout; Default apps — change mime handler; Session — logout/reboot/shutdown via logind. All pages have inline loading/error state and do not crash the shell when a D-Bus service is missing.
- v0.3: session lock blocks input & closes all other surfaces; palette JSON changes → shell reload < 1 s; 24-hour soak drift ≤ ±5%.

## 9. Risks and open questions
- SNI behavior varies between apps (Electron/Discord); needs a simple menu fallback.
- Quality of software text rendering (FreeType+Harfbuzz+pixman) must be tested on the fonts used (FiraCode Nerd Font, UI sans).
- Dependency on the output format of `mmsg watch` in mango 0.19.23 — mango version changes shift the adapter.
- Audio event source: PipeWire native (libpipewire) vs polling `wpctl` — see TRD.
- Final UI font (Inter/Geist not installed yet; use the system sans fallback for now).

## 10. References
- Feature behavior: currently running DMS 2.1 (Quickshell) — reference only, not a dependency.
- Alternative architecture: Noctalia Shell v5 (native C++, Wayland + OpenGL ES).
- Mockup: `mockups/desktop.html` (see the same file).

# ADR-0008 — Settings covers the OS: system backend providers

Status: Accepted (2026-12-31)

## Context
The owner wants Darth Shell's Settings to be on par with DMS: not only shell options, but settings for the whole OS (network, bluetooth, audio, display, power, theme, keyboard, default apps, session). DMS does this by talking directly to system services (NetworkManager, BlueZ, PipeWire, UPower, etc.) inside the shell process.

## Decision
The Settings panel is split into two groups in the sidebar: **Shell** (10 pages) and **System** (9 pages). Each System page is implemented as a **provider** in `src/services/system/` that talks directly to D-Bus/PipeWire/adapter (no CLI shell-out except documented fallbacks):

| Page | Backend |
|---|---|
| Display | compositor adapter (mode/scale/arrangement per output; mango via IPC/adapter) + `wp_gamma_control_v1` for night light |
| Network | NetworkManager D-Bus (`org.freedesktop.NetworkManager`): list, connect, disconnect, forget |
| Bluetooth | BlueZ D-Bus + `org.bluez.Agent1` for pairing |
| Audio | PipeWire/WirePlumber: default sink/source, volume, mute, per-app volume |
| Power | `net.hadess.PowerProfiles`, UPower (battery), login1 (brightness/idle/inhibit) |
| Theme & Fonts | portal Settings (color-scheme), dconf for GTK/icon/cursor GSettings keys, fontconfig for fonts, palette generator (matugen/kde-material-you-colors), wallpaper via adapter |
| Keyboard | compositor adapter (layout/variant/repeat) |
| Default apps | read/write XDG `mimeapps.list` |
| Session | login1 (logout/reboot/shutdown/suspend) |

- **Event-driven state**: all providers subscribe to D-Bus/PipeWire signals and cache state; the UI reads the cache; no periodic polling while the panel is closed.
- **Polkit**: privileged actions trigger polkit; Darth Shell registers as `org.freedesktop.PolicyKit1.Agent` so the prompt appears as a shell modal, falling back to the system agent.
- **Failure isolation**: providers report state `{ok, loading, error}`; pages show errors inline; a missing service (e.g. BlueZ down) does not stop other pages or the shell.
- **Compositor adapter extended**: `adapters/` gains optional per-compositor operations: `listOutputs/setOutput`, `setKeymap`, `setWallpaper`, `nightLight`. Operations not supported by mango are marked `unsupported` and their controls are disabled with a note.

## Rejected alternatives
- Shelling out to CLIs (`nmcli`, `bluetoothctl`, `wpctl`, `gsettings`) for all pages: fragile, locale-dependent, unstable output parsing.
- Delegating OS settings to external apps (nm-connection-editor, blueman): not as integrated as DMS.
- Linking glib/GIO for GSettings: adds a heavy dependency; dconf D-Bus + portal Settings is enough.

## Consequences
The code surface grows (9 providers + polkit agent), but is isolated per file and tested with D-Bus mocks/unit tests. Each provider has its own acceptance criteria in PRD §8. New OS features only need a new provider + schema page.

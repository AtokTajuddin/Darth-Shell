# ADR-0005 — Config and theme

Status: Accepted (2026-12-31)

## Context
DMS currently uses JSON settings + Material You-derived colors (kde-material-you-colors / matugen installed). The owner wants full control over appearance and hot reload.

## Decision
- **`config.zon`** (Zig Object Notation, read via `std.zon`) for layout/behavior: bar modules, position, sizes, animation on/off, popup behavior.
- **`palette.json`** separate for colors, compatible with matugen / kde-material-you-colors output; the default is embedded in the binary.
- **Hot reload** via inotify; parse failure → keep using the old config + error notification.
- Default visual tokens follow the "Quiet Glass" language (see PRD §7 and mockup).

## Rejected alternatives
- TOML/YAML: needs an extra parser; ZON is already in std.
- QML/JS config: pulls in the runtime we want to avoid.

## Consequences
The config is tied to the Zig version on upgrade; the schema is documented in `docs/config.md` and validated with error messages that point to the field.

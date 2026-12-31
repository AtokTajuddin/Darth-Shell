# ADR-0007 — Integrated Settings panel (DMS style)

Status: Accepted (2026-12-31)

## Context
DMS has a complete Settings panel that is the owner's main tool for configuring shell appearance/behavior. Darth Shell must have parity: every option can be changed from the UI, not only by editing files.

## Decision
- Settings is a **layer-shell overlay surface inside the same process** (not a separate app), opened with `Super+,` or `darth settings`.
- Layout: centered window 1180×740; **11-category sidebar** (Appearance, Bar, Dashboard, Dock, Notifications, Launcher, OSD & Media, Lock screen, Shortcuts, Services, About) + **Ctrl+K search**; scrollable content; footer "Changes apply live" + "Reset section" + "Done".
- **Single source of truth**: a single schema in `config/schema.zig` declares every field (category, label, type, range, default). UI controls are generated from the schema; config parser, Settings, and docs use the same schema.
- **Live apply**: edit → validate → atomic write (tmp + rename) to `config.zon`/`palette.json` → in-process reload; parse error → revert + toast.
- **Completeness enforced by test**: a test ensures every `config.zon` field has a control in Settings, and vice versa.
- Full keyboard navigation: ↑↓ sidebar, Tab between controls, Ctrl+K search, Esc closes; sliders can be scrolled.

## Rejected alternatives
- Separate GTK/Qt app: adds dependency + process + RSS.
- Manual file editing only: not as "complete" as DMS and prone to typos.
- Settings without search: too many fields for linear navigation.

## Consequences
The config schema must carry UI metadata; every new feature that adds a config field must add a schema entry + label (and it automatically appears in Settings). v1 dictionary/translation text: static Indonesian/English in schema labels.

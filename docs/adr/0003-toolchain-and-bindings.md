# ADR-0003 — Toolchain and bindings

Status: Accepted (2026-12-31)

## Context
Zig 0.17.1 is available in the CachyOS repo (0.17.1-1.1). `wayland-scanner` is on the system; the protocol XML is not (the `wlr-protocols` package is not installed).

## Decision
- Pin Zig **0.17.1**; build with `zig build`.
- Wayland bindings: **system `libwayland-client` + `wayland-scanner`-generated code** (client header + C glue) compiled by the Zig build, called via `@cImport`/extern.
- Protocol XML is vendored in `protocols/` (not dependent on system packages).
- Direct C interop for: sd-bus, pixman-1, freetype2, harfbuzz, fontconfig, libpipewire-0.3.
- Vendored single-header: `stb_image`, `nanosvg`.

## Rejected alternatives
- `zig-wayland` (third-party Zig bindings): adds yet another external package that must track the Zig version.
- Pure Zig implementation of the Wayland protocol: large effort, no product value.

## Consequences
The build needs system packages (wayland, libsystemd, pixman, freetype2, harfbuzz, fontconfig, pipewire) + Zig 0.17.1; there is no runtime dependency other than those shared libraries. Zig upgrades are done deliberately in a separate commit.

# ADR-0003 — Toolchain dan binding

Status: Accepted (2026-12-31)

## Konteks
Zig 0.17.1 tersedia di repo CachyOS (0.17.1-1.1). `wayland-scanner` ada di sistem; XML protokol tidak (paket `wlr-protocols` tidak terpasang).

## Keputusan
- Pin Zig **0.17.1**; build dengan `zig build`.
- Binding Wayland: **`libwayland-client` sistem + kode hasil `wayland-scanner`** (client header + glue C) dikompilasi oleh build Zig, dipanggil via `@cImport`/extern.
- XML protokol di-vendor di `protocols/` (tidak bergantung paket sistem).
- C interop langsung untuk: sd-bus, pixman-1, freetype2, harfbuzz, fontconfig, libpipewire-0.3.
- Vendor single-header: `stb_image`, `nanosvg`.

## Alternatif yang ditolak
- `zig-wayland` (binding Zig pihak ketiga): menambah satu lagi paket eksternal yang harus mengikuti versi Zig.
- Implementasi protokol Wayland murni Zig: kerja besar, tanpa nilai produk.

## Konsekuensi
Build butuh paket sistem (wayland, libsystemd, pixman, freetype2, harfbuzz, fontconfig, pipewire) + Zig 0.17.1; tidak ada dependency runtime selain shared library tersebut. Upgrade Zig dilakukan sadar dengan commit terpisah.

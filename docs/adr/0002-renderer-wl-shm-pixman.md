# ADR-0002 — Renderer: wl_shm + pixman, tanpa EGL/GLES di v1

Status: Accepted (2026-12-31)

## Konteks
Surface shell kecil (bar 36px, popup ≤ 420×640, OSD). Mango/SceneFX sudah menyediakan blur latar untuk layer surface (`blur_layer=1`). GPU: NVIDIA RTX 3070 Laptop, driver 620.85.02. Prioritas: RSS rendah, frame time stabil, bebas bug driver.

## Keputusan
Render software ke buffer `wl_shm` (RGBA premultiplied, double buffer memfd per surface) memakai **pixman**. Teks: FreeType + HarfBuzz dengan glyph cache. Latar "kaca" = alpha fill + hairline; blur latar murni tugas compositor.

## Alternatif yang ditolak
- **EGL/OpenGL ES (zigglgen/wgpu)**: menambah kompleksitas driver, VRAM, dan jalur bug EGL di NVIDIA/Wayland; nilainya kecil untuk area sesedikit ini.
- **GTK4 (jalur Pearl)**: menarik dependensi berat dan tema GTK; sulit mengontrol styling penuh.
- **QML/Quickshell (DMS)**: yang justru ingin diganti.

## Konsekuensi
- Positif: RSS kecil, tidak ada VRAM tambahan, perilaku deterministik, mudah diuji golden-PNG.
- Negatif: animasi besar (mis. fullscreen backdrop blur) tidak cocok; jika kelak butuh efek GPU, renderer punya interface internal yang bisa diimplementasikan ulang dengan EGL.

# ADR-0002 — Renderer: wl_shm + pixman, no EGL/GLES in v1

Status: Accepted (2026-12-31)

## Context
Shell surfaces are small (bar 36px, popup ≤ 420×640, OSD). Mango/SceneFX already provides background blur for layer surfaces (`blur_layer=1`). GPU: NVIDIA RTX 3070 Laptop, driver 620.85.02. Priorities: low RSS, stable frame time, free of driver bugs.

## Decision
Software render to `wl_shm` buffers (premultiplied RGBA, double-buffered memfd per surface) using **pixman**. Text: FreeType + HarfBuzz with glyph cache. "Glass" background = alpha fill + hairline; background blur is purely the compositor's job.

## Rejected alternatives
- **EGL/OpenGL ES (zigglgen/wgpu)**: adds driver complexity, VRAM, and EGL bug paths on NVIDIA/Wayland; little value for areas this small.
- **GTK4 (Pearl path)**: pulls heavy dependencies and GTK theming; hard to control styling fully.
- **QML/Quickshell (DMS)**: the very thing being replaced.

## Consequences
- Positive: small RSS, no extra VRAM, deterministic behavior, easy golden-PNG testing.
- Negative: large animations (e.g. fullscreen backdrop blur) are not a good fit; if GPU effects are needed later, the renderer has an internal interface that can be reimplemented with EGL.

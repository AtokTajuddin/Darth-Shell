# ADR-0004 — Model proses, event loop, dan disiplin memori

Status: Accepted (2026-12-31)

## Konteks
Target RSS idle ≤ 40 MB (stretch ≤ 28 MB), drift 24 jam ≤ ±5%, idle tanpa wake, animasi p95 ≤ 8 ms.

## Keputusan
- **Satu proses, satu thread**, event loop `poll()` atas semua fd (Wayland, sd-bus, PipeWire, pipe adapter, timerfd, signalfd).
- **Damage-driven rendering**: frame hanya bila ada state berubah/ticker animasi; idle → `poll` timeout -1.
- **Tanpa alokasi di render path**: arena per-frame + kapasitas tetap untuk semua koleksi; cache dibatasi (glyph atlas, ikon, notif history, clipboard).
- **Adapter = child process** (`mmsg watch`), crash → restart backoff.
- **Config reload** via inotify tanpa restart proses.

## Alternatif yang ditolak
- Multi-proses (bar terpisah dari service): komunikasi + RSS total lebih besar.
- Thread pool untuk raster font: data asing ke event loop; kompleksitas sinkronisasi tidak sebanding.

## Konsekuensi
Semua callback harus non-blocking dan cepat; pekerjaan berat (scan .desktop, shaping teks) dilakukan sekali lalu di-cache. Pengukuran performa jadi bagian dari definition of done tiap milestone.

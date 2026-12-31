# ADR-0006 — Adapter compositor: mango via mmsg

Status: Accepted (2026-12-31)

## Konteks
mango 0.19.23 menyediakan `mmsg` (socket `$XDG_RUNTIME_DIR/mango-<pid>.sock`): query `get ...`, stream `watch all-tags | focusing-client | all-clients | all-monitors | last_open_surface ...`, dan `dispatch <func>,<arg>`. DMS berjalan di atasnya, jadi protokol layer-shell + ext-session-lock terbukti didukung.

## Keputusan
Implementasi adapter mango memakai **`mmsg` sebagai child process**:
- Stream untuk event: `watch all-tags`, `watch focusing-client`, `watch all-clients`, `watch all-monitors`.
- Aksi: `mmsg dispatch view,<tag>`, `mmsg dispatch focusclient,...`, dll. (daftar final diverifikasi saat implementasi).
- Output di-parse sebagai JSON lines; field tak dikenal diabaikan; fixture output asli disimpan di `tests/fixtures/`.

## Alternatif yang ditolak
- Bicara langsung ke socket Unix mango: lebih cepat sedikit, tetapi format internal tidak stabil dan tanpa dokumentasi.
- Library C mango: tidak tersedia sebagai API publik.

## Konsekuensi
Latensi event = latensi pipe (sub-milidetik); jika `mmsg` berubah, hanya `adapters/mango.zig` + fixture yang perlu diubah. Core tidak tahu apa pun tentang mango.

# ADR-0001 — Target: Wayland layer-shell, mango-first, adapter boundary

Status: Accepted (2026-12-31)

## Konteks
Pemilik menjalankan mango 0.19.23 (dwl + SceneFX) dengan DMS/Quickshell sebagai shell harian. Pilihan yang ditawarkan: (A) mango-only native Zig, (B) prototipe Quickshell lalu port, (C) core generik + adapter sejak awal. Pemilik memilih A dengan disiplin C.

## Keputusan
Shell ditulis native di Zig untuk Wayland. Semua interaksi dengan compositor untuk **state window/workspace** lewat satu modul `adapters/` (implementasi pertama: mango via `mmsg`). Core (bar, popup, notifikasi, tray, OSD) hanya memakai protokol Wayland standar (`zwlr_layer_shell_v1`, `wl_shm`, `wl_seat`, D-Bus). XWayland tidak disentuh shell.

## Alternatif yang ditolak
- **B (Quickshell lab → port)**: UI ditulis dua kali; angka RAM/smooth QML bukan target final; runtime QML tetap berat.
- **C penuh (multi-compositor sejak hari 1)**: kerja awal membengkak untuk abstraksi yang belum diuji.
- **X11**: ditinggalkan; bukan solusi masalah aplikasi; fitur modern (fractional scale, VRR/HDR) hilang.

## Konsekuensi
- Positif: iterasi cepat di sesi sekarang; batas adapter jelas; core tidak terkunci mango.
- Negatif: dukungan kompositor lain harus menambah adapter + test; perubahan IPC mango menggeser adapter.

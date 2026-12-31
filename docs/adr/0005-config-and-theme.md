# ADR-0005 — Config dan tema

Status: Accepted (2026-12-31)

## Konteks
DMS sekarang memakai pengaturan JSON + warna hasil Material You (kde-material-you-colors / matugen terpasang). Pemilik ingin kontrol penuh atas tampilan dan hot reload.

## Keputusan
- **`config.zon`** (Zig Object Notation, dibaca `std.zon`) untuk layout/perilaku: modul bar, posisi, ukuran, animasi on/off, perilaku popup.
- **`palette.json`** terpisah untuk warna, kompatibel dengan output matugen / kde-material-you-colors; default tertanam di binary.
- **Hot reload** via inotify; parse gagal → tetap pakai config lama + notifikasi error.
- Token visual default mengikuti bahasa "Quiet Glass" (lihat PRD §7 dan mockup).

## Alternatif yang ditolak
- TOML/YAML: butuh parser tambahan; ZON sudah di std.
- QML/JS config: menarik runtime yang ingin dihindari.

## Konsekuensi
Config terikat versi Zig saat upgrade; skema didokumentasikan di `docs/config.md` dan divalidasi dengan pesan error yang menunjuk field.

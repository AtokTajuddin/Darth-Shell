# ADR-0007 — Settings panel terpadu (ala DMS)

Status: Accepted (2026-12-31)

## Konteks
DMS memiliki panel Settings lengkap yang jadi alat utama pemilik mengatur tampilan/behavior shell. Darth Shell harus punya paritas: semua opsi bisa diubah dari UI, bukan hanya dengan menyunting file.

## Keputusan
- Settings adalah **surface layer-shell overlay di dalam proses yang sama** (bukan aplikasi terpisah), dibuka `Super+,` atau `darth settings`.
- Tata letak: window terpusat 1180×740; **sidebar 11 kategori** (Appearance, Bar, Dashboard, Dock, Notifications, Launcher, OSD & Media, Lock screen, Shortcuts, Services, About) + **search Ctrl+K**; konten ber-scroll; footer "Changes apply live" + "Reset section" + "Done".
- **Satu sumber kebenaran**: skema tunggal `config/schema.zig` mendeklarasikan setiap field (kategori, label, tipe, range, default). Kontrol UI dibangkitkan dari skema; parser config, Settings, dan docs memakai skema yang sama.
- **Live apply**: edit → validasi → tulis atomik (tmp + rename) ke `config.zon`/`palette.json` → reload in-process; parse error → revert + toast.
- **Kelengkapan dijaga test**: test memastikan setiap field `config.zon` punya kontrol di Settings, dan sebaliknya.
- Navigasi keyboard penuh: ↑↓ sidebar, Tab antar kontrol, Ctrl+K search, Esc menutup; slider bisa di-scroll.

## Alternatif yang ditolak
- Aplikasi GTK/Qt terpisah: menambah dependency + proses + RSS.
- Hanya edit file manual: tidak "lengkap" seperti DMS dan rawan typo.
- Settings tanpa search: terlalu banyak field untuk navigasi linear.

## Konsekuensi
Skema config harus punya metadata UI; setiap fitur baru yang menambah field config wajib menambah entri skema + label (dan otomatis muncul di Settings). Teks dict/terjemahan v1: Indonesia/English statis di label skema.

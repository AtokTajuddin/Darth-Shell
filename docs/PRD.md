# PRD — Darth Shell: desktop shell Wayland native Zig (mango-first)

Status: Draft untuk review · Tanggal: 2026-12-31 · Pemilik: m00nspectre
Nama produk: **Darth Shell** · biner: `darth` · repo: `darth-shell` · config: `~/.config/darth/`
Slogan: **"Where the beauty meets scarcity"** — jangan jadikan keterbatasan hardware sebagai alasan; constraint adalah bahan desain (RAM ketat, tanpa GPU, tanpa runtime berat justru yang membentuk estetika ini).

## 1. Ringkasan
Shell desktop Wayland yang ditulis dari nol di **Zig** untuk sesi **mango 0.19.23**, menggantikan DMS (Quickshell/QML) sebagai shell harian. Arsitektur: core memakai protokol Wayland standar, semua yang mango-spesifik diisolasi dalam satu modul adapter. Fokus utama: UI/UX presisi, animasi mulus, RAM rendah dan stabil.

## 2. Masalah
- DMS/Quickshell berjalan, tetapi membawa runtime Qt6/QML: RSS besar dan berfluktuasi sehingga memori sulit diprediksi.
- Detail tampilan yang diinginkan sulit dikontrol penuh tanpa menulis shell sendiri.
- Ingin kepemilikan penuh atas shell dan belajar Zig + Wayland.

## 3. Tujuan dan metrik sukses

| Metrik | Target | Cara ukur |
|---|---|---|
| Penggantian DMS di sesi harian mango | Semua modul Must v0.3 jalan tanpa DMS/Quickshell | Uji sesi manual |
| RSS idle (bar + semua service) | ≤ 40 MB (stretch ≤ 28 MB) | `VmRSS` di /proc setelah 5 menit idle |
| Stabilitas memori | 24 jam: drift ≤ ±5% dan ≤ 3 MB | Soak test, sampling 60 dtk |
| CPU idle | 0 wake tanpa event; CPU ≈ 0% | `strace -c -e poll` / perf 10 dtk |
| Latensi buka popup | ≤ 50 ms sampai frame pertama | Timestamp frame callback |
| Budget animasi | p95 frame ≤ 8 ms pada 1920×1200@60 | Frame callback delta |
| Waktu start | ≤ 150 ms sampai bar terpetakan | Log monotonic |
| Kualitas UI | Token konsisten, HiDPI 1.0/1.25/1.5/2.0, multi-monitor | Review visual + checklist |

## 4. Non-goals (v1)
- Bukan compositor/WM; bukan XWayland (urusan compositor); bukan X11.
- Multi-compositor runtime: core siap, tetapi hanya adapter mango yang diuji.
- Tidak ada plugin/scripting runtime, GUI settings app, atau lock screen multi-user.
- Tidak ada dependency Qt/QML, GTK, EGL/GLES, atau glib di jalur produksi.

## 5. Pengguna dan skenario
Satu pengguna (pemilik): sesi kerja harian + meeting (Zoom/Discord), laptop + monitor eksternal, HiDPI.

Skenario utama: login → bar + dock tampil; pindah tag; buka control center; notifikasi masuk; kontrol media; launcher; OSD volume/brightness; lock.

## 6. Lingkup fitur

| Modul | Prioritas | Ringkasan |
|---|---|---|
| Bar | Must (v0.1) | Per-output: tag pills, judul window fokus, clock+tanggal, indikator volume/baterai/network/wifi/bt, jam |
| Dashboard (DMS × Caelestia) | Must (v0.1) | Satu panel terpadu: quick tiles, slider volume & brightness, kartu media, kalender bulanan, statistik sistem (CPU/RAM/disk/net), notifikasi terpadu + DND |
| Notifications | Must (v0.1) | Server `org.freedesktop.Notifications`, history, DND, aksi |
| Launcher | Must (v0.2) | Cari aplikasi (.desktop XDG), keyboard-first, jalankan tanpa shell |
| OSD | Must (v0.2) | Volume, brightness, caps/layout, indikator DND |
| Tray (SNI) | Should (v0.2) | StatusNotifierWatcher + item + menu |
| Media (MPRIS) | Should (v0.2) | Kartu media di bar & control center |
| Dock | Should (v0.2) | App pinned + running, indicator, minimize/activate |
| Lock screen | Should (v0.3) | `ext-session-lock-v1` + PAM |
| Settings (Shell + OS) | Must (v0.2) | Satu panel terpadu ala DMS. **Shell**: Appearance, Bar, Dashboard, Dock, Notifications, Launcher, OSD & Media, Lock screen, Shortcuts, About. **System (OS)**: Display, Network, Bluetooth, Audio, Power, Theme & Fonts, Keyboard, Default apps, Session. Sidebar 2 grup + search Ctrl+K; semua field `config.zon` bisa diubah; live apply tanpa restart |
| Tema/palette | Should (v0.3) | Baca palette JSON (matugen / kde-material-you-colors), hot reload |
| Clipboard history | Could (v0.3) | Riwayat terbatas via wl_data_device |
| OSD wallpaper/screenshot | Could | Lewat portal, bukan inti |

## 7. Kebutuhan UX
- **Bahasa visual "Quiet Glass"**: bar mengapung sebagai island kaca gelap di atas wallpaper; blur disediakan compositor (mango `blur_layer`), shell hanya alpha + hairline 1px. Aksen lavender mengikuti palette wallpaper.
- **Token**: radius island 13, panel 24, tile 14, dock 24; grid 4/8px; tinggi bar 36; hairline `rgba(255,255,255,.10)`; teks utama `#EEF0F6`, sekunder 62%, tersier 40%; kontras teks ≥ 4.5:1.
- **Motion**: masuk 180 ms, keluar 140 ms, `cubic-bezier(.2,.8,.2,1)`; popup scale 0.96→1 + fade; pill aktif melebar; perpindahan tag **tanpa animasi** (harus terasa instan); `prefers-reduced-motion` / opsi config = matikan animasi.
- **Input**: keyboard-first (launcher, navigasi popup dengan panah, Esc menutup), pointer, scroll di slider/volume; focus ring 2px aksen; target klik ≥ 28px.
- **Dashboard terpadu (DMS × Caelestia)**: notifikasi, kalender, media, quick tiles, slider, dan statistik sistem dalam satu panel dua kolom (760px): kolom kiri kontrol, kolom kanan kalender + statistik + notifikasi. Kalender lokal dari tanggal sistem; DND toggle di header notifikasi.
- **Settings (Shell + OS, ala DMS)**: panel overlay terpusat (1180×760) dengan sidebar dua grup + search (Ctrl+K), konten ber-scroll per bagian, perubahan langsung diterapkan (live apply) tanpa restart, tombol "Reset section"; navigasi penuh keyboard (↑↓ sidebar, Tab antar kontrol, Esc menutup); pintasan `Super+,` / `darth settings`.
  - **Shell**: Appearance, Bar, Dashboard, Dock, Notifications, Launcher, OSD & Media, Lock screen, Shortcuts, About.
  - **System (OS)**: Display (mode/scale/arrangement/VRR via adapter, night light), Network (Wi-Fi scan/connect/forget via NetworkManager), Bluetooth (scan/pair/connect/forget via BlueZ), Audio (default sink/source, volume, mute, per-app via PipeWire/WirePlumber), Power (power profile, brightness, idle/sleep), Theme & Fonts (GTK/Qt/icon/cursor/font, color-scheme, wallpaper, palette), Keyboard (layout/variant/repeat via adapter), Default apps (mimeapps.list), Session (logout/reboot/shutdown/poweroff via logind).
  - Operasi ber-privilese memakai **polkit**; prompt autentikasi tampil sebagai modal Darth Shell (agent polkit bawaan), fallback ke agent sistem. Error/loading selalu ditampilkan inline di halaman terkait.
- **Multi-monitor & HiDPI**: bar per output; output primer dapat meng-host popup; skala 1.25/1.5 harus tajam (fractional scale + viewport, bukan stretch bitmap).

## 8. Kriteria penerimaan
- v0.1: bar muncul di semua output, tag sinkron dengan mango dalam < 100 ms setelah event `mmsg watch all-tags`; popup control center buka/tutup < 50 ms; notifikasi dari `notify-send` tampil dan bisa ditutup; idle RSS ≤ 40 MB; 0 wake tanpa event.
- v0.2: launcher menemukan semua entri .desktop dan bisa menjalankannya tanpa shell perantara; tray SNI menampilkan item & menu; OSD volume mengikuti perubahan `wpctl`/PipeWire.
- Settings (Shell): setiap field di `config.zon` punya kontrol di panel Settings (dijaga test kelengkapan skema); perubahan tampil < 1 frame tanpa restart; search menemukan setiap halaman/kontrol; config ditulis atomik (tmp + rename) dan reload bersih.
- Settings (OS): Network — daftar jaringan Wi-Fi muncul, connect/disconnect/forget bekerja via NetworkManager; Bluetooth — scan, pair, connect, forget via BlueZ; Audio — perubahan default sink/source & volume langsung terdengar; Power — ganti power profile dan brightness berefek; Display — ganti mode/scale/arrangement lewat adapter (sesuai yang didukung mango); Theme & Fonts — ganti GTK/Qt/icon/cursor/font, color-scheme, wallpaper tercermin di app; Keyboard — ganti layout; Default apps — ganti handler mime; Session — logout/reboot/shutdown via logind. Semua halaman punya state loading/error inline dan tidak membuat shell crash bila service D-Bus tidak ada.
- v0.3: session lock menahan input & menutup semua surface lain; palette JSON berubah → shell reload < 1 dtk; soak 24 jam drift ≤ ±5%.

## 9. Risiko dan pertanyaan terbuka
- Perilaku SNI antar-app (Electron/Discord) berbeda-beda; butuh fallback menu sederhana.
- Kualitas rendering teks software (FreeType+Harfbuzz+pixman) harus diuji pada font yang dipakai (FiraCode Nerd Font, sans UI).
- Ketergantungan pada format output `mmsg watch` mango 0.19.23 — perubahan versi mango menggeser adapter.
- Sumber event audio: PipeWire native (libpipewire) vs polling `wpctl` — lihat TRD.
- Font UI final (Inter/Geist belum terpasang; pakai fallback sans sistem dulu).

## 10. Referensi
- Perilaku fitur: DMS 2.1 (Quickshell) yang sedang berjalan — hanya referensi, bukan dependency.
- Arsitektur alternatif: Noctalia Shell v5 (C++ native, Wayland + OpenGL ES).
- Mockup: `mockups/desktop.html` (lihat di file yang sama).

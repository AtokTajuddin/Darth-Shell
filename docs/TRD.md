# TRD — Darth Shell

Status: Draft untuk review · Tanggal: 2026-12-31 · Pasangan: PRD.md, adr/*
Slogan: *"Where the beauty meets scarcity"* — batas hardware (tanpa GPU, RSS ketat, satu proses) diperlakukan sebagai bahan desain, bukan keluhan.

## 1. Arsitektur
```
┌─────────────────────── Darth Shell (single process) ──────────────────────┐
│ main.zig — event loop tunggal (poll)                                        │
│                                                                             │
│  wl/        koneksi Wayland, registry, output, seat, surface, layer, shm   │
│  render/    pixman canvas, rounded rect, hairline, glyph atlas, ikon       │
│  ui/        layout solver (flex), widget tree, router, hit-test, animasi   │
│  shell/     state global, damage scheduler, ticker, config                 │
│  services/  notif, sni tray, mpris, upower, audio, brightness, launcher    │
│  adapters/  adapter.zig (interface) + mango.zig (mmsg watch/dispatch)      │
└─────────────────────────────────────────────────────────────────────────────┘
      fd: wl_display, sd-bus, pipewire, adapter pipes, timerfd, signalfd
```

## 2. Stack dan dependensi

| Komponen | Pilihan | Alasan |
|---|---|---|
| Bahasa & build | Zig 0.17.1 (pin), `zig build` | Satu toolchain, C interop langsung, tanpa runtime |
| Wayland client | `libwayland-client` sistem + binding hasil `wayland-scanner` (dikompilasi via zig) | Protokol terkini, tanpa dependency ekosistem |
| Protokol XML | Vendored di `protocols/`: wlr-layer-shell-unstable-v1, ext-session-lock-v1, xdg-output-unstable-v1, xdg-activation-v1, fractional-scale-v1, viewporter, wlr-data-control (clipboard, v0.3) | Tidak bergantung paket `wlr-protocols` sistem |
| Raster | `pixman-1` | Cepat untuk area kecil, stabil, tersedia |
| Teks | `freetype2` + `harfbuzz` + `fontconfig` | Shaping benar, lookup font sistem |
| D-Bus | `sd-bus` (libsystemd) | Event-driven, ringan, tanpa libdbus |
| Audio | `libpipewire-0.3` (subscribe default sink + volume) | Tanpa polling CLI |
| Ikon | `nanosvg` (vendor, SVG UI), `stb_image` (vendor, PNG ikon tema) | Tanpa GTK/Qt |
| Config | `config.zon` (std.zon) + `palette.json` | Native Zig, tanpa parser tambahan |
| Tidak dipakai | Qt/QML, GTK, EGL/GLES, glib/GIO, libdbus | — |

## 3. Struktur repo
```
darth-shell/
  build.zig  build.zig.zon
  protocols/        # XML + hasil generate
  src/main.zig
  src/wl/  src/render/  src/ui/  src/shell/  src/services/  src/adapters/  src/config/  src/settings/
  assets/           # ikon UI svg, default palette, font config
  docs/             # PRD, TRD, ADR, plan
  mockups/          # referensi visual
  scripts/soak.sh   # pengukuran RSS/CPU
  tests/
```

## 4. Protokol Wayland dan antarmuka eksternal

| Antarmuka | Pemakaian |
|---|---|
| wl_compositor, wl_shm | Surface + buffer software (memfd, double buffer per surface) |
| wl_seat (keyboard, pointer) | Input, keyboard grab untuk launcher/popup |
| wl_output | Geometri output, mode, scale |
| wl_keyboard + xkbcommon | Hotkey global & text input di Launcher/Settings (tanpa IME di v1) |
| wp_gamma_control_v1 (wlr) | Night light (jika didukung mango — diverifikasi saat implementasi) |
| org.freedesktop.NetworkManager (+ Settings, Agent) | Halaman Network: scan Wi-Fi, connect/disconnect/forget, state |
| org.bluez (+ Agent1) | Halaman Bluetooth: scan, pair, connect, forget |
| PipeWire + WirePlumber (D-Bus) | Halaman Audio: default sink/source, volume, mute, per-app |
| net.hadess.PowerProfiles, org.freedesktop.UPower, org.freedesktop.login1 | Halaman Power + brightness + Session + inhibit |
| org.freedesktop.portal.Settings, ca.desrt.dconf | Theme & Fonts: color-scheme (portal), key GTK/icon/cursor via dconf (tanpa glib) |
| org.freedesktop.PolicyKit1 (AuthenticationAgent) | Prompt autentikasi OS sebagai modal shell |
| zwlr_layer_shell_v1 | Bar, dock, popup, OSD, launcher (anchor + exclusive zone + keyboard interactivity) |
| wp_fractional_scale_v1 + wp_viewporter | Skala 1.25/1.5 tanpa blur |
| zxdg_output_manager_v1 | Nama output untuk config per-monitor |
| xdg_activation_v1 | Memberi fokus ke app yang diluncurkan |
| wl_data_device | (v0.3) clipboard history |
| ext_session_lock_v1 | Lock screen (v0.3) |
| org.freedesktop.Notifications | Server notifikasi (implementasi sendiri) |
| org.kde.StatusNotifierWatcher + Item | Tray; menu digambar shell |
| org.mpris.MediaPlayer2.* | Client media |
| org.freedesktop.UPower, org.freedesktop.login1 | Baterai, brightness, inhibit idle |
| org.freedesktop.portal.Settings | Opsi color-scheme (membaca preferensi sistem) |
| PipeWire | Event volume/mute/default sink |
| mango `mmsg` | `watch all-tags | focusing-client | all-clients | all-monitors`; `dispatch <func,...>` |

## 5. Model proses, event loop, memori
- **Satu proses, satu thread.** Event loop **`epoll`** (`epoll_create1`/`epoll_ctl`/`epoll_wait`, level-triggered) menyatukan fd: `wl_display`, sd-bus, PipeWire, pipe child adapter, timerfd (animasi/clock), signalfd. Tiap fd ready di-drain sampai EAGAIN sebelum kembali ke `epoll_wait`.
- **Render on demand.** Damage → jadwalkan frame; `wl_surface.frame` callback untuk animasi; saat idle `poll` timeout -1 (nol wake).
- **IPC & sinkronisasi.** Tanpa semaphore/mutex di hot path: semua IPC berbasis fd non-blocking dalam satu event loop. Tiap fd di-drain sampai EAGAIN → update cache state → tandai dirty; render paling banyak sekali per vblank (coalescing). Panggilan D-Bus selalu async (pending reply), tidak ada blocking call di main loop. Bila kelak ada thread pekerja (mis. decode gambar), wake-up memakai `eventfd` + ring SPSC, bukan semaphore per pesan.
- **Alokasi.** Arena per-frame di-reset tiap frame; render path bebas alokasi heap; semua koleksi state berkapasitas tetap (notif history 100, clipboard 30).
- **Cache terbatas.** Glyph atlas 1024×512 (LRU 512 entry), ikon 64, string intern table; semuanya punya batas atas sehingga RSS stabil. Kebijakan eviksi: **LRU** O(1) (intrusive doubly-linked list + hash map, kapasitas tetap) untuk glyph, hasil shaping teks, dan ikon; entri "hot" (ikon tray/dock yang selalu tampil) di-**pin** di daftar tetap sehingga tidak pernah tersapu (memberi manfaat LFU tanpa aging). **LFU/TinyLFU** (window LRU + main LFU dengan decay) baru dipertimbangkan jika profil hit-rate menunjukkan thrash — bukan default (YAGNI). Riwayat notifikasi/clipboard = ring FIFO, bukan LRU.
- **Adapter sebagai child process.** `mmsg watch ...` di-spawn dan dibaca per-baris; jika mati, restart dengan backoff eksponensial (0.5s → 10s).
- **Ketahanan.** D-Bus putus → reconnect backoff; compositor hilang → exit bersih; error fatal → log ring buffer + exit code.

## 6. Subsistem
- **Renderer**: pixman image RGBA premultiplied di atas shm buffer; rounded rect via mask cache; glass = alpha fill + hairline (blur latar dari compositor); glyph cache bitmap FreeType + shaping HarfBuzz; ikon SVG diraster via nanosvg lalu di-cache per ukuran; ikon aplikasi dari tema (index.theme → PNG 48/64) via stb_image dengan fallback glyph.
- **UI/layout**: solver flexbox-lite (row/col, gap, padding, grow/fixed); widget tree dibangun ulang saat state berubah (bukan tiap frame); hit region; animasi nilai (ease-out) digerakkan ticker.
- **Config/theme**: `config.zon` (posisi bar, modul, ukuran, perilaku) + `palette.json` (warna); inotify hot reload; default tertanam di binary. Skema tunggal di `config/schema.zig` (label, kategori, tipe, range) dipakai parser, UI Settings, dan dokumentasi.
- **Settings**: overlay layer-shell di proses yang sama; kontrol UI dibangkitkan dari skema; edit → validasi → tulis atomik (tmp + rename) → reload in-process; parse error → revert + toast; sidebar dua grup (Shell 10 halaman, System 9 halaman) + search + navigasi keyboard; dibuka `Super+,` / `darth settings`.
- **System providers** (`src/services/system/`): satu provider per halaman OS — `net.zig` (NetworkManager), `bt.zig` (BlueZ), `audio.zig` (WirePlumber), `power.zig` (PowerProfiles/UPower/login1), `display.zig` (adapter compositor + gamma), `theme.zig` (portal Settings + dconf + fontconfig + palette), `input.zig` (adapter layout keyboard), `apps.zig` (mimeapps.list), `session.zig` (logind). Semua state di-cache dan di-update dari sinyal D-Bus/PipeWire (bukan polling); halaman membaca state cache, aksi memanggil metode D-Bus/adapter; error permukaan per-provider (loading/ok/error) sehingga halaman lain tetap hidup.
- **Polkit agent**: mendaftar `org.freedesktop.PolicyKit1.Agent` di sesi; request autentikasi tampil sebagai surface modal (password field + pesan); fallback ke agent sistem bila ada.
- **Launcher**: scan XDG_DATA_DIRS/applications, parse `.desktop` (Exec, Name, Icon, NoDisplay), cache dengan mtime, exec langsung fork/exec tanpa `sh -c` (kecuali entri butuh shell ditandai).
- **Dashboard**: panel terpadu dua kolom; kalender dihitung lokal dari RTC/tanggal sistem (tanpa jaringan); statistik sistem dari `/proc/stat`, `/proc/meminfo`, `statvfs`, `/proc/net/dev` (sampling 1 dtk hanya saat panel terbuka).
- **Notifikasi**: state machine (notify/replace/close/action, timeout, DND, history), menggambar popup & center.
- **Adapter**: `adapter.zig` mendefinisikan `pollFd`, `dispatch`, callback event (tags, clients, focus, monitors); `mango.zig` mem-parse JSON lines dari `mmsg watch`.

## 7. HiDPI dan multi-monitor
Skala logis per output; buffer = `ceil(logical × scale)`, pratinjau lewat viewporter; font raster pada ukuran fisik; bar per output dengan `exclusive_zone` = tinggi bar + margin (atau overlay jika config menginginkan bar mengapung di atas window).

## 8. Testing dan verifikasi
- `zig build test`: parser mmsg JSON, parser .desktop, config.zon, state machine notifikasi, solver layout, animasi/ticker.
- Golden render: widget → pixman → PNG, dibandingkan dengan referensi di `tests/golden/`.
- Integrasi: jalankan compositor nested (mango/labwc di atas `WAYLAND_DISPLAY` headless) + smoke script untuk layer-shell dan adapter.
- Perf: `scripts/soak.sh` sampling `VmRSS`, CPU, jumlah wake; ASan/leak check pada debug build (GPA).

## 9. Risiko teknis dan mitigasi

| Risiko | Dampak | Mitigasi |
|---|---|---|
| Format `mmsg watch` berubah | Adapter rusak | Parser toleran field hilang; versi mango dicek saat start; unit test fixture |
| Font rendering software kurang halus | UI kurang tajam | Golden test; hinting config; opsi upgrade renderer ke EGL di belakang interface |
| Tray SNI app-specific | Menu tidak konsisten | Fallback menu generik + batas kedalaman |
| Multi-monitor mixed DPI | Blur/teks salah | Test 1.0 + 1.5; viewporter wajib |
| PipeWire API berubah | Audio mati | Fallback polling `wpctl get-volume` tiap 500 ms bila subscribe gagal |

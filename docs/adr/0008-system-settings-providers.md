# ADR-0008 — Settings mencakup OS: provider backend sistem

Status: Accepted (2026-12-31)

## Konteks
Pemilik ingin Settings Darth Shell setara DMS: bukan hanya opsi shell, tapi pengaturan seluruh OS (jaringan, bluetooth, audio, display, power, tema, keyboard, aplikasi default, sesi). DMS melakukannya dengan berbicara langsung ke layanan sistem (NetworkManager, BlueZ, PipeWire, UPower, dll) di dalam proses shell.

## Keputusan
Panel Settings dibagi dua grup di sidebar: **Shell** (10 halaman) dan **System** (9 halaman). Setiap halaman System diimplementasikan sebagai **provider** di `src/services/system/` yang berbicara langsung ke D-Bus/PipeWire/adapter (tanpa shell-out CLI kecuali fallback terdokumentasi):

| Halaman | Backend |
|---|---|
| Display | adapter compositor (mode/scale/arrangement per output; mango via IPC/adapter) + `wp_gamma_control_v1` untuk night light |
| Network | NetworkManager D-Bus (`org.freedesktop.NetworkManager`): list, connect, disconnect, forget |
| Bluetooth | BlueZ D-Bus + `org.bluez.Agent1` untuk pairing |
| Audio | PipeWire/WirePlumber: default sink/source, volume, mute, per-app volume |
| Power | `net.hadess.PowerProfiles`, UPower (baterai), login1 (brightness/idle/inhibit) |
| Theme & Fonts | portal Settings (color-scheme), dconf untuk key GSettings GTK/icon/cursor, fontconfig untuk font, palette generator (matugen/kde-material-you-colors), wallpaper via adapter |
| Keyboard | adapter compositor (layout/variant/repeat) |
| Default apps | baca/tulis `mimeapps.list` XDG |
| Session | login1 (logout/reboot/shutdown/suspend) |

- **State event-driven**: semua provider subscribe sinyal D-Bus/PipeWire dan menyimpan cache state; UI membaca cache; tidak ada polling berkala saat panel tertutup.
- **Polkit**: aksi ber-privilese memicu polkit; Darth Shell mendaftar sebagai `org.freedesktop.PolicyKit1.Agent` sehingga prompt tampil sebagai modal shell, fallback ke agent sistem.
- **Isolasi kegagalan**: provider melaporkan state `{ok, loading, error}`; halaman menampilkan error inline; service yang tidak ada (mis. BlueZ mati) tidak menghentikan halaman lain atau shell.
- **Adapter compositor diperluas**: `adapters/` mendapat operasi opsional per-kompositor: `listOutputs/setOutput`, `setKeymap`, `setWallpaper`, `nightLight`. Yang tidak didukung mango ditandai `unsupported` dan kontrolnya dinonaktifkan dengan keterangan.

## Alternatif yang ditolak
- Shell-out ke CLI (`nmcli`, `bluetoothctl`, `wpctl`, `gsettings`) untuk semua halaman: rapuh, locale-dependent, parsing output labil.
- Menyerahkan pengaturan OS ke aplikasi eksternal (nm-connection-editor, blueman): tidak terpadu seperti DMS.
- Melink glib/GIO untuk GSettings: menambah dependency berat; cukup dconf D-Bus + portal Settings.

## Konsekuensi
Luas permukaan kode bertambah (9 provider + polkit agent), tetapi terisolasi per file dan teruji dengan mock D-Bus/unit test. Setiap provider punya acceptance criteria sendiri di PRD §8. Fitur baru di OS cukup menambah provider + halaman skema.

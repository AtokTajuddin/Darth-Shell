# ADR-0009 — IPC event-driven tanpa semaphore; eventfd hanya bila ada thread pekerja

Status: Accepted (2026-12-31)

## Konteks
Pemilik bertanya apakah handling IPC (compositor/adapter/D-Bus/PipeWire) perlu memakai **semaphore** agar tetap cepat. Sumber IPC Darth Shell: Wayland (`wl_display`), adapter mango (`mmsg watch` child pipe), D-Bus via sd-bus (NetworkManager, BlueZ, notifikasi, MPRIS, UPower, logind, polkit), PipeWire (audio), timerfd (animasi/clock), signalfd (SIGCHLD/SIGTERM).

## Keputusan
- **Semaphore/mutex bukan mekanisme IPC**; itu primitif sinkronisasi antar-thread. Darth Shell single-threaded, jadi tidak ada lock/semaphore di jalur data.
- Semua IPC adalah **fd non-blocking** yang di-multiplex **`epoll`** (`epoll_create1` + `epoll_ctl` sekali per fd + `epoll_wait`). Level-triggered (default) cukup: tiap fd ready di-drain sampai EAGAIN. epoll dipilih ketimbang `poll()` karena jumlah fd akan tumbuh (4 pipe adapter mango, fd sd-bus, PipeWire, timerfd, signalfd, polkit) dan `epoll_wait` hanya mengembalikan fd yang siap — biaya per wake tidak naik seiring fd.
- Pola per iterasi loop: drain tiap fd sampai EAGAIN → update cache state → tandai dirty; render dijadwalkan lewat `wl_surface.frame` sehingga maksimal satu frame per vblank (16.6 ms @60Hz).
- **D-Bus selalu async** (`sd_bus_call_async`/`sd_bus_send`, pending reply ditangani callback); tidak ada blocking call di main loop.
- **Adapter child** (`mmsg watch`): pipe stdout, parser baris JSON inkremental; event cepat di-coalesce — sebelum render hanya nilai terakhir yang dipakai (mis. 10 perubahan tag beruntun = 1 render).
- Urutan pemrosesan per iterasi: (1) event Wayland (frame callback, input), (2) event adapter, (3) D-Bus/PipeWire, (4) timer; render dijadwalkan di akhir bila dirty.
- Bila kelak ada **thread pekerja** (decode gambar/ikon besar): ring buffer SPSC lock-free + `eventfd` untuk membangunkan loop, join via atomic flag. Semaphore POSIX tetap tidak dipakai.
- Target terukur: event → frame ≤ 1 frame (p95 ≤ 16.6 ms); event adapter → pill bar berubah ≤ 50 ms p95; wake idle = 0.

## Alternatif yang ditolak
- Semaphore per pesan: syscall + blocking tak perlu tanpa thread; menambah kompleksitas tanpa manfaat.
- Queue polling periodik (mis. cek `mmsg` tiap 100 ms): wake boros dan menambah latensi/CPU idle.
- `poll()`/`select()`: scan O(n) tiap wake; untuk < 10 fd memang cukup, tetapi epoll sama sederhananya (satu shim libc tipis) dan tidak perlu ditulis ulang saat fd bertambah.
- D-Bus sinkron / blocking read: membekukan UI saat NetworkManager/BlueZ lambat.
- Multi-thread penuh: kompleksitas sinkronisasi + RSS naik, melanggar target memori.

## Konsekuensi
Semua provider dan adapter wajib non-blocking dan callback-nya cepat (pekerjaan berat di-cache atau dipecah). Latensi diukur dengan timestamp monotonic di test integrasi; trade-off diterima: satu event loop berarti satu operasi lambat harus dicegah lewat disiplin kode, bukan diisolasi oleh lock.

# Claude Usage Monitor

Monitor limit Claude (session 5 jam dan weekly) yang tampil **langsung di ikon Dock** macOS. Angkanya
resmi dari Anthropic dan update **realtime** selama kamu bekerja di Claude Code (didorong langsung oleh Claude Code lewat statusLine, tanpa polling).
Mau lihat detail? Klik ikonnya, window detail langsung muncul.

> Tool komunitas, **bukan produk resmi Anthropic** dan tidak berafiliasi dengan Anthropic. Ia memakai endpoint
> yang tidak didokumentasikan (lihat [Keterbatasan](#keterbatasan)), jadi bisa berhenti bekerja kapan saja.

<p align="center">
  <img src="docs/window.png" alt="Window detail Claude Usage: kartu Session 5 jam dan Weekly dengan bar kotak siku, garis hitam penanda waktu, jam reset, dan info pace" width="400">
</p>

## Tampilan ikon

Dua angka besar kotak siku (gaya 7-segmen) di atas tile gelap, tanpa label. Keduanya adalah persen **terpakai**:

| Posisi | Arti |
|---|---|
| Atas | Limit session 5 jam |
| Bawah | Limit weekly (all models) |

Warna angka: **hijau** di bawah 70%, **kuning** mulai 70%, **merah** mulai 90%.
Saat data belum ada, ikon menampilkan `--`.

Kotak kecil di pojok kanan ikon membandingkan pemakaian dengan garis waktu di bar (kanan atas = limit 5 jam, kanan bawah = weekly):
**kuning** = mendekati garis (pemakaian sudah 80% dari posisi garis), **merah** = sudah melewati garis, tidak ada kotak = aman.
Default-nya hanya limit 5 jam. Ganti lewat **Indicator di ikon** di window detail: 5 jam saja, weekly saja, atau 5 jam dan weekly.

Di Dock sungguhan (angka atas = limit 5 jam, bawah = weekly):

<p align="center">
  <img src="docs/dock.png" alt="Ikon Claude Usage di Dock macOS menampilkan 27 di atas (hijau) dan 89 di bawah (kuning)" width="340">
</p>

Semua kondisi warna, di latar terang dan gelap:

<p align="center">
  <img src="docs/icon-states.png" alt="Ikon Dock di latar terang dan gelap: 43 dan 21 (hijau), 75 dan 60 (kuning), 95 dan 100 (merah)" width="600">
</p>

## Window detail

Klik ikon di Dock. Isinya satu kartu per limit (session, weekly all models, dan weekly per model kalau ada):
persen terpakai dan sisa, bar kotak siku, jam reset (24 jam, zona waktu lokal) plus sisa waktunya, plus tombol **Refresh sekarang** (⌘R).

Di tiap bar ada **garis hitam tipis = posisi waktu sekarang** di dalam window (5 jam / 7 hari). Kalau ujung fill ada di kiri garis, kamu aman. Kalau fill sudah melewati garis, baris oranye di bawahnya bilang pemakaianmu setara jam berapa dan berapa lama harus istirahat supaya garis menyusul.
Window dibuat saat dibuka dan dibuang saat ditutup.
Menutup window tidak mematikan app. Untuk keluar: ⌘Q.

## Syarat

- macOS. Diuji di Apple Silicon (macOS 27); Intel dan versi macOS lain belum diuji. Target minimum di `Info.plist` adalah macOS 12.
- Xcode Command Line Tools (`xcode-select --install`), untuk `swiftc`
- [Claude Code](https://claude.com/claude-code) sudah terpasang dan sudah login (`claude auth status` harus `loggedIn: true`).
  App memakai login yang sama, tidak ada konfigurasi tambahan.

## Install

```bash
git clone https://github.com/hidayat-io/claude-usage-monitor.git
cd claude-usage-monitor
./app/build.sh
open ~/Applications/"Claude Usage.app"
```

`build.sh` menjalankan test logika inti dulu (build berhenti kalau ada yang gagal), meng-compile app,
membuat ikon, men-sign ad-hoc, lalu memasangnya ke `~/Applications/Claude Usage.app`.

Supaya ikon selalu ada di Dock: klik kanan ikon **Claude Usage** → Options → **Keep in Dock**.
Supaya jalan otomatis setelah restart: Options → **Open at Login**.

### Hubungkan ke Claude Code (realtime, disarankan)

Tanpa langkah ini app tetap jalan, tapi hanya memakai polling ke endpoint Anthropic yang di-rate-limit (lihat bawah).

```bash
cp statusline/claude-usage-statusline.sh ~/.claude/claude-usage-statusline.sh
chmod +x ~/.claude/claude-usage-statusline.sh
```

Lalu tambahkan ke `~/.claude/settings.json` (butuh `jq`, sudah ada di macOS terbaru atau `brew install jq`):

```json
"statusLine": {
  "type": "command",
  "command": "~/.claude/claude-usage-statusline.sh"
}
```

Claude Code akan menjalankan script itu tiap ada respons baru dan mengirim JSON berisi `rate_limits`. Script menulis
data ke `~/.claude/usage-latest.json` dan memberi tahu app lewat notifikasi Darwin (`notifyutil`), jadi ikon update
seketika. Di status line Claude Code juga muncul ringkasan sesi itu, misalnya
`Opus 5.5 · medium · 5h 43% reset 10:30 · 7d 21% reset Dec 10 15:00` (model, effort, lalu limit beserta jam reset).
Model dan effort diambil dari input statusLine tiap sesi, jadi masing-masing terminal menampilkan miliknya sendiri.
Beberapa sesi Claude Code bisa berjalan bersamaan dan menulis file yang sama, jadi script me-merge per window:
yang `resets_at`-nya lebih baru menang, dan kalau sama, persen yang lebih tinggi menang. Sesi idle dengan angka lama
tidak bisa menimpa angka yang lebih baru.
Kalau kamu sudah punya `statusLine` sendiri, panggil script ini dari dalamnya (script membaca stdin dan mencetak ringkasan ke stdout).

Update setelah mengubah kode: quit app (⌘Q), jalankan `./app/build.sh` lagi, buka app.

## Cara kerja

Ada dua sumber data, dipakai berurutan:

1. **Statusline Claude Code (utama, realtime).** Claude Code mengirim `rate_limits.five_hour` dan
   `rate_limits.seven_day` (`used_percentage` 0-100 dan `resets_at` epoch detik) ke script `statusLine`. Script menulis
   `~/.claude/usage-latest.json` lalu memicu notifikasi Darwin; app yang mendengarkan langsung membaca file itu dan
   menggambar ulang ikon. Tidak ada polling dan tidak ada panggilan jaringan. Data dianggap segar selama kurang dari
   10 menit.
2. **Endpoint Anthropic (cadangan).** Kalau tidak ada data segar (tidak ada sesi Claude Code yang aktif, atau script
   belum dipasang), app membaca token login Claude Code dari keychain macOS (`Claude Code-credentials`, lewat
   `/usr/bin/security`, di-cache sampai mendekati kedaluwarsa) dan memanggil
   `https://api.anthropic.com/api/oauth/usage` (balasan sekitar 0,4 detik). Token hanya dikirim ke `api.anthropic.com`,
   tidak ditulis ke disk atau log. Hanya jalur ini yang menyediakan kartu per model (mis. Weekly Fable).
3. **`claude -p "/usage"` (cadangan terakhir).** Kalau endpoint juga gagal (token kedaluwarsa, offline, format berubah).
   Lebih lambat (sekitar 50 detik per panggilan) karena CLI ikut menganalisis log lokal, jadi pada jalur ini polling
   turun ke tiap 5 menit.

Persen terpakai digambar langsung ke ikon Dock (gambar ulang hanya kalau angka berubah).

### Jadwal refresh dan perlindungan rate limit

| Kondisi | Perilaku |
|---|---|
| Ada data statusline segar | Tidak ada panggilan API sama sekali; ikon update tiap Claude Code mengirim data |
| Tidak ada data statusline, angka tidak berubah | Polling API tiap 180 detik (bisa diganti lewat dropdown **Auto refresh** di window) |
| Tidak ada data statusline, angka baru berubah | Polling API tiap 120 detik |
| Klik **Refresh sekarang** | Langsung ambil data baru, jeda minimal 10 detik antar klik |
| Kena `429` dari Anthropic | Backoff eksponensial 2, 4, 8 menit, maksimum 15 menit (menghormati `Retry-After`), tanpa fallback CLI |
| Mac tidak disentuh > 10 menit dan window tertutup | Polling turun ke tiap 5 menit |
| Mac bangun dari tidur | Refresh otomatis setelah jaringan naik |

Endpoint `/api/oauth/usage` **tidak didokumentasikan resmi** oleh Anthropic dan di-rate-limit per akun.
Saat kena `429`, responsnya hanya `Retry-After: 0` tanpa petunjuk berapa lama harus menunggu, jadi batas pastinya
tidak diketahui. Dengan polling tiap 60 detik (versi awal) kena `429` dalam pengujian, karena itu interval dilonggarkan
ke 120-180 detik. Endpoint yang sama juga dipakai `/usage` di Claude Code dan tool monitor lain, jadi memakai
beberapa tool sekaligus atau sering mengetik `/usage` ikut menghabiskan jatahnya.

## Resource

Diukur satu kali di satu Mac Apple Silicon, app idle beberapa menit, 1 proses saja (tanpa WebKit dan tanpa server):

| Metrik | Nilai |
|---|---|
| Memori (footprint) | ±33 MB |
| CPU idle | 0,0% |
| Idle wakeups | 0 |

## Test

Logika inti (parsing respons API dan output CLI, format jam 24 jam, backoff, parsing token) ada di
`app/Core.swift` dan dites tanpa UI:

```bash
cd app
swiftc -warnings-as-errors Core.swift tests/main.swift -o /tmp/core_tests && /tmp/core_tests
# semua lulus
./statusline/test.sh   # test script statusLine (merge antar sesi, format tampilan)
```

## Struktur

```
app/
  main.swift       App: ikon Dock, window detail, polling
  Core.swift       Logika murni yang dites (parsing, jeda, token)
  tests/main.swift Test logika inti
  make_icon.swift  Pembuat ikon app (untuk Finder/Launchpad)
  Info.plist
  build.sh         Test, compile, sign, pasang ke ~/Applications
statusline/
  claude-usage-statusline.sh  Script statusLine Claude Code (menulis data dan memberi tahu app)
usage_monitor.py   Versi web (server Python, stdlib saja) untuk OS lain
test_usage_monitor.py
```

### Versi web (opsional, bukan untuk Mac)

`usage_monitor.py` adalah versi lain berupa halaman web lokal, memakai logika yang sama dan hanya butuh Python 3:

```bash
python3 usage_monitor.py   # lalu buka http://127.0.0.1:8765
python3 -m unittest        # test-nya
```

Server hanya listen di `127.0.0.1`. Pembacaan token memakai keychain macOS, jadi di OS lain hanya jalur fallback
`claude -p "/usage"` yang bisa jalan (lambat).

## Keterbatasan

- Khusus macOS (Swift/AppKit dan keychain). Versi web hanya lengkap di Mac.
- Akun yang dipantau adalah akun yang login di Claude Code di Mac ini, bukan sesi login di browser.
  Limit dipakai bersama oleh claude.ai dan Claude Code, jadi kalau akunnya sama, angkanya sama.
- Karena endpoint tidak resmi, Anthropic bisa mengubahnya kapan saja. Kalau itu terjadi, app otomatis jatuh ke
  `claude -p "/usage"` (lebih lambat, tapi tetap jalan).
- Data realtime hanya mengalir selama Claude Code aktif di Mac ini. Pemakaian dari device lain baru terlihat setelah ada respons baru di Mac ini atau lewat polling cadangan.
- Data statusline hanya berisi limit 5 jam dan weekly (all models); kartu per model hanya dari endpoint cadangan.
- Dokumentasi Claude Code menyebut `rate_limits` untuk subscriber Pro, Max, dan Ultra. Di akun Team field ini terbukti muncul pada pengujian awal; untuk plan lain belum diuji.
- Tidak ada notifikasi atau alert saat limit hampir habis. Indikatornya hanya warna angka di ikon.

## Troubleshooting

| Gejala | Penyebab dan solusi |
|---|---|
| Ikon menampilkan `--` terus | Cek `claude auth status`. Kalau belum login, jalankan `claude` dan login. Buka window detail untuk melihat pesan error. |
| Window menampilkan "Kena rate limit Anthropic (429)" | App mundur sendiri (menunggu 2, 4, 8 menit, maksimum 15) dan mencoba lagi otomatis; biasanya pulih sendiri. Jangan klik Refresh berulang atau menjalankan `/usage` terus, karena itu memperpanjang blokir. |
| Angka terasa terlambat | Update tiap 120-180 detik (plus toleransi hemat energi). Klik **Refresh sekarang** untuk data saat itu juga. |

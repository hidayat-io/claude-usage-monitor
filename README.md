# Claude Usage Monitor

Monitor limit Claude (session 5 jam dan weekly) yang tampil **langsung di ikon Dock** macOS. Angkanya
resmi dari Anthropic, sama dengan yang kamu lihat di `/usage`, dan update otomatis tiap 60 detik.
Mau lihat detail? Klik ikonnya, window detail langsung muncul.

> Tool komunitas, **bukan produk resmi Anthropic** dan tidak berafiliasi dengan Anthropic. Ia memakai endpoint
> yang tidak didokumentasikan (lihat [Keterbatasan](#keterbatasan)), jadi bisa berhenti bekerja kapan saja.

## Tampilan ikon

Dua angka besar, tanpa label dan tanpa background. Keduanya adalah persen **terpakai**:

| Posisi | Arti |
|---|---|
| Atas | Limit session 5 jam |
| Bawah | Limit weekly (all models) |

Warna angka: **hijau** di bawah 70%, **kuning** mulai 70%, **merah** mulai 90%.
Saat data belum ada, ikon menampilkan `--`.

## Window detail

Klik ikon di Dock. Isinya satu kartu per limit (session, weekly all models, dan weekly per model kalau ada):
persen terpakai dan sisa, progress bar, jam reset (24 jam, zona waktu lokal), plus tombol **Refresh sekarang** (⌘R).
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

Update setelah mengubah kode: quit app (⌘Q), jalankan `./app/build.sh` lagi, buka app.

## Cara kerja

1. Token login Claude Code dibaca dari keychain macOS (item `Claude Code-credentials`) lewat `/usr/bin/security`,
   di-cache sampai mendekati kedaluwarsa, lalu dipakai untuk memanggil
   `https://api.anthropic.com/api/oauth/usage` (balasan sekitar 0,4 detik).
   Token hanya dikirim ke `api.anthropic.com`, tidak ditulis ke disk atau log.
2. Persen terpakai digambar langsung ke ikon Dock (gambar ulang hanya kalau angka berubah).
3. Kalau API gagal (token kedaluwarsa, offline, format berubah), app jatuh ke `claude -p "/usage"`.
   Ini lebih lambat (sekitar 50 detik per panggilan) karena CLI ikut menganalisis log lokal, jadi pada jalur ini
   polling turun ke tiap 5 menit.

### Jadwal refresh dan perlindungan rate limit

| Kondisi | Perilaku |
|---|---|
| Normal | Refresh tiap 60 detik |
| Klik **Refresh sekarang** | Langsung ambil data baru, jeda minimal 10 detik antar klik |
| Kena `429` dari Anthropic | Backoff eksponensial 2, 4, 8 menit, maksimum 15 menit (menghormati `Retry-After`), tanpa fallback CLI |
| Mac tidak disentuh > 10 menit dan window tertutup | Polling turun ke tiap 5 menit |
| Mac bangun dari tidur | Refresh otomatis setelah jaringan naik |

Endpoint `/api/oauth/usage` **tidak didokumentasikan resmi** oleh Anthropic dan tidak mengirim header rate-limit,
jadi batas amannya tidak diketahui. Interval 60 detik dan backoff di atas adalah mitigasinya.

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
# 26/26 lulus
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
- Tidak ada notifikasi atau alert saat limit hampir habis. Indikatornya hanya warna angka di ikon.

## Troubleshooting

| Gejala | Penyebab dan solusi |
|---|---|
| Ikon menampilkan `--` terus | Cek `claude auth status`. Kalau belum login, jalankan `claude` dan login. Buka window detail untuk melihat pesan error. |
| Window menampilkan "Kena rate limit Anthropic (429)" | Normal, app mundur sendiri dan mencoba lagi otomatis. Tidak perlu klik Refresh berulang. |
| Angka terasa terlambat | Update maksimal tiap 60 detik (plus toleransi hemat energi ±6 detik). Klik **Refresh sekarang** untuk data saat itu juga. |

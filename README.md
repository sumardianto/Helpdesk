# Helpdesk Web

Helpdesk berbasis web untuk seluruh karyawan, **tanpa biaya dan tanpa server**:

- Laporan masuk lewat **web** (login Google/Microsoft) atau **email** ke `helpdesk@perusahaan.co.id`, lalu menjadi tiket.
- Tiket ditugaskan otomatis ke petugas yang bebannya paling ringan.
- Tiket yang lama tidak direspon **dieskalasi otomatis** ke supervisor, lalu ke manager.
- Status semua tiket bisa dipantau lewat dashboard dan papan Kanban.

**Langkah pasang:** [docs/PANDUAN-PEMASANGAN.md](docs/PANDUAN-PEMASANGAN.md) · **Untuk admin Microsoft 365:** [docs/PANDUAN-ADMIN-M365.md](docs/PANDUAN-ADMIN-M365.md)

| Dashboard | Kanban |
|---|---|
| ![Dashboard](docs/gambar/dashboard.png) | ![Kanban](docs/gambar/kanban.png) |

*Tampilan dengan data contoh.*

## Arsitektur

```mermaid
flowchart LR
  K[Karyawan] -- browser --> GP[GitHub Pages<br/>web statis]
  K -- email --> MB[(Kotak helpdesk@<br/>Microsoft 365)]
  GP -- login Google / Microsoft<br/>RPC aman --> SB[(Supabase<br/>database + logika tiket)]
  CRON[pg_cron<br/>tiap 1 & 5 menit] --> SB
  CRON --> EF[Edge Function<br/>mail-sync]
  EF -- baca & kirim email<br/>Microsoft Graph --> MB
  EF --> SB
```

| Bagian | Isi |
|---|---|
| `web/` | Aplikasi satu halaman (HTML/CSS/JS tanpa build), diterbitkan ke GitHub Pages |
| `supabase/01-setup.sql` | Tabel, aturan akses, dan seluruh logika: SLA jam kerja, penugasan, eskalasi, antrian email, dashboard |
| `supabase/02-jadwal.sql` | Jadwal otomatis (pg_cron) |
| `supabase/functions/mail-sync/` | Membaca kotak helpdesk menjadi tiket/balasan, dan mengirim notifikasi email |
| `.github/workflows/` | Terbit otomatis ke Pages, uji otomatis, dan menjaga Supabase tetap aktif |
| `test/` | Uji database, uji fungsi email (Graph tiruan), dan uji tampilan di browser |

## Fitur

| Area | Fitur |
|---|---|
| Pelapor | Login Google/Microsoft (akun pribadi pun bisa), buat tiket dengan lampiran, saran panduan otomatis saat mengetik, pantau & balas tiket, konfirmasi selesai, nilai 1–5, batalkan tiket, pengumuman gangguan |
| Lewat email | Email baru menjadi tiket; balasan (berdasarkan kode `[TKT-…]` di subjek) masuk ke tiket yang sama; balas **SELESAI** untuk menutup; petugas juga bisa membalas lewat email; balasan otomatis/out-of-office diabaikan; lampiran ikut tersimpan |
| Petugas | Kanban (geser antar status), daftar tiket dengan filter, balas, catatan internal, template balasan, ambil tiket, tunggu pelapor, tandai selesai, status cuti, buat tiket atas nama penelepon/tamu |
| Atasan | Eskalasi L1 (supervisor) → L2 (manager) dengan email, tandai ditanggapi, alihkan petugas, pindah kategori/departemen, blokir spam, ringkasan pagi via email, ekspor CSV |
| SLA | Target respon & penyelesaian per prioritas, dihitung jam kerja (08–17, Sen–Jum, minus hari libur) atau 24/7 untuk Kritis; peringatan saat sisa SLA < 20%; tutup otomatis 72 jam |
| Admin | Pengguna & peran, departemen & atasan, kategori, SLA, hari libur, panduan, pengumuman (bisa dikirim email ke semua), pengaturan aplikasi |

## Peran

| Peran | Melihat | Bisa |
|---|---|---|
| Pelapor | Tiket miliknya | Membuat, membalas, mengonfirmasi, menilai, membatalkan |
| Petugas | Semua tiket departemennya + yang ditugaskan kepadanya | Membalas, mengubah status/prioritas/kategori, mengambil tiket |
| Supervisor | Semua tiket departemennya | + Mengalihkan, menanggapi eskalasi L1, mengelola panduan & pengumuman |
| Manager | Semua tiket | + Menanggapi eskalasi L2 |
| Admin | Semua | + Pengguna, departemen, kategori, SLA, pengaturan |

Keamanan: tabel database tidak bisa diakses langsung dari browser. Semua permintaan lewat fungsi yang memeriksa peran, dan lampiran hanya bisa dibuka oleh orang yang berhak melihat tiketnya.

## Menjalankan uji di komputer sendiri (opsional, untuk pengembang)

Butuh PostgreSQL 14+ dan Node.js 20+ (Linux/WSL).

```bash
sudo ./test/run-db-test.sh                       # alur lengkap di database
node --test test/mail-sync.test.mjs              # fungsi email dengan Microsoft Graph tiruan
sudo ./test/reset-db.sh && sudo -u postgres psql -d hdweb < test/demo-seed.sql
node test/e2e.mjs                                # uji tampilan di Chromium
node test/dev-server.mjs                         # coba web di http://localhost:4100 dengan data contoh
```

Di mode coba lokal, ganti pengguna dengan menjalankan `localStorage.setItem('mock_email', 'budi.santoso@gmail.com')` di konsol browser, lalu muat ulang halaman.

# Panduan Pemasangan Helpdesk Web

Semua langkah dilakukan lewat **browser**. Tidak perlu memasang program apa pun di komputer, kecuali GitHub Desktop bila Anda memilih cara itu di langkah 1.
Perkiraan waktu: **1–2 jam**, belum termasuk menunggu admin Microsoft 365.

| Yang dibutuhkan | Biaya |
|---|---|
| Akun GitHub | Gratis |
| Akun Supabase (bisa masuk pakai akun GitHub) | Gratis |
| Akun Google (untuk tombol "Masuk dengan Google") | Gratis |
| Bantuan admin Microsoft 365, lihat [PANDUAN-ADMIN-M365.md](PANDUAN-ADMIN-M365.md) | — |
| Akses DNS domain `perusahaan.co.id` (untuk alamat `helpdesk.perusahaan.co.id`) | — |

> **Mulai dari mana?** Kirim [PANDUAN-ADMIN-M365.md](PANDUAN-ADMIN-M365.md) ke admin Microsoft 365 **sekarang**, karena prosesnya bisa memakan waktu. Langkah 1–6 di bawah bisa dikerjakan sambil menunggu. Web sudah bisa dipakai tanpa email; email baru aktif di langkah 8.

---

## 1. Simpan kode di GitHub

1. Daftar/masuk di **https://github.com**.
2. Klik **+** (kanan atas) → **New repository**. Isi Repository name `helpdesk`, pilih **Public**, lalu **Create repository**.
   *Repo publik diperlukan untuk GitHub Pages gratis. Kode memang terlihat publik, tetapi data tiket tetap privat di database dan tidak ada kunci rahasia di dalam kode.*
3. Unggah isi folder `helpdesk-web` (hasil ekstrak zip):
   - **Cara termudah di Windows:** pasang **GitHub Desktop** → *File → Clone repository* → pilih `helpdesk` → salin seluruh isi folder `helpdesk-web` ke folder hasil clone → *Commit to main* → *Push origin*.
   - **Lewat browser:** di halaman repo klik **uploading an existing file**, seret semua isi folder (termasuk folder `.github`), lalu **Commit changes**. Folder `.github` tersembunyi di Windows Explorer; aktifkan *View → Hidden items*.

## 2. Buat database di Supabase

1. Buka **https://supabase.com** → **Start your project** → masuk dengan GitHub.
2. **New project**:
   - Name `helpdesk`
   - Database Password: buat yang kuat lalu simpan
   - Region **Southeast Asia (Singapore)**
   - Klik **Create new project** dan tunggu ±2 menit.
3. Menu kiri **SQL Editor** → **New query** → buka file `supabase/01-setup.sql`, salin **seluruh** isinya, tempel → **Run**. Harus muncul *Success*.
4. Jadikan diri Anda admin. Di query baru, ganti emailnya, lalu Run:
   ```sql
   select private.make_admin('emailanda@gmail.com', 'Nama Anda');
   ```
   Gunakan email Google atau Outlook yang akan Anda pakai untuk login.
5. Catat dua nilai dari **Project Settings → Data API** dan **API Keys**:
   - **Project URL**, contoh `https://abcdxyz.supabase.co`
   - **anon / publishable key**, yaitu kunci publik
   - ⚠️ Jangan pernah menaruh **service_role / secret key** di web atau GitHub.

## 3. Tombol "Masuk dengan Google"

1. Buka **https://console.cloud.google.com** → buat project baru `Helpdesk`.
2. **APIs & Services → OAuth consent screen** (atau *Google Auth Platform*):
   - User type **External**
   - App name `Helpdesk`
   - Isi email dukungan
   - Simpan, lalu **Publish app** agar semua orang bisa login, bukan hanya akun uji.
3. **Credentials → Create credentials → OAuth client ID**:
   - Application type: **Web application**
   - **Authorized redirect URIs:** salin dari Supabase *Authentication → Sign In / Providers → Google* (bentuknya `https://abcdxyz.supabase.co/auth/v1/callback`)
   - Klik **Create**, lalu catat **Client ID** dan **Client secret**.
4. Di Supabase **Authentication → Sign In / Providers → Google**: aktifkan, tempel Client ID & Client secret → **Save**.

## 4. Tombol "Masuk dengan Microsoft / Outlook"

Butuh *Helpdesk Login* dari admin Microsoft 365 (Bagian B panduan admin). Kirimkan ke admin alamat callback dari Supabase *Authentication → Sign In / Providers → Azure*.

Di Supabase **Authentication → Sign In / Providers → Azure**:
1. Aktifkan.
2. Isi Application (client) ID dan Secret Value.
3. **Azure Tenant URL** biarkan kosong (atau `https://login.microsoftonline.com/common`) agar akun Outlook/Hotmail pribadi juga bisa masuk.
4. Klik **Save**.

> Sebelum ini siap, tombol Microsoft akan gagal. Sementara itu, hapus `'azure'` dari `loginProviders` di `web/config.js`.

## 5. Terbitkan web di GitHub Pages

1. Di GitHub, buka `web/config.js` → ikon ✏️ (Edit). Isi `supabaseUrl` dan `supabaseAnonKey` dari langkah 2.5 → **Commit changes**.
2. **Settings → Pages → Build and deployment → Source: GitHub Actions**.
3. Buka tab **Actions** dan tunggu workflow **Terbitkan web** berwarna hijau (±1 menit). Alamat sementara: `https://<username>.github.io/helpdesk/`.
4. **Alamat sendiri** `helpdesk.perusahaan.co.id`:
   - Di pengelola DNS domain, tambah catatan **CNAME**: nama `helpdesk`, nilai `<username>.github.io`.
   - **Settings → Pages → Custom domain** → isi `helpdesk.perusahaan.co.id` → **Save**.
   - Setelah centang hijau muncul, aktifkan **Enforce HTTPS**. Sertifikat HTTPS bisa butuh hingga 24 jam.
5. Di Supabase **Authentication → URL Configuration**:
   - **Site URL:** `https://helpdesk.perusahaan.co.id`
   - **Redirect URLs:** tambahkan `https://helpdesk.perusahaan.co.id/**` dan `https://<username>.github.io/helpdesk/**`

Buka alamat web, login dengan email admin Anda, lalu menu **Pengaturan → Aplikasi**:
- Isi nama aplikasi.
- Isi **Alamat web** (`https://helpdesk.perusahaan.co.id`); alamat ini dipakai untuk tautan di email.
- Isi email helpdesk.

## 6. Isi data organisasi (di web, menu Pengaturan & Pengguna)

1. **Pengguna → + Tambah:** daftarkan setiap staf beserta **email Google/Outlook yang ia pakai login**, peran (Petugas / Supervisor / Manager), dan departemen.
2. **Pengaturan → Departemen & atasan:** pilih Supervisor (penerima eskalasi L1) dan Manager (L2) untuk tiap departemen.
3. Sesuaikan **Kategori**, **SLA**, **Hari libur**, dan **Panduan/FAQ**.
4. Minta setiap staf login sekali. Titik hijau di menu Pengguna menandakan akunnya sudah terhubung.

Karyawan lain cukup membuka alamat web dan login. Mereka otomatis menjadi **Pelapor**.

## 7. Fungsi email (Edge Function)

1. Supabase **Edge Functions → Deploy a new function → Via Editor**.
2. Ganti nama fungsi menjadi **`mail-sync`**, hapus contoh kode, lalu tempel seluruh isi `supabase/functions/mail-sync/index.ts` → **Deploy function**.
3. Di halaman fungsi `mail-sync`, **matikan** opsi verifikasi JWT (*Verify JWT / Enforce JWT verification*). Fungsi ini sudah memeriksa kunci rahasianya sendiri (`CRON_SECRET`).
4. **Edge Functions → Secrets**, tambahkan:

| Key | Value |
|---|---|
| `CRON_SECRET` | teks acak panjang buatan Anda, mis. `hd-7Kp2...` |
| `MAIL_PROVIDER` | `none` dulu; ganti `graph` setelah admin M365 selesai |
| `MS_TENANT_ID` | dari admin (nilai 1) |
| `MS_CLIENT_ID` | dari admin (nilai 2) |
| `MS_CLIENT_SECRET` | dari admin (nilai 3) |
| `MS_MAILBOX` | `helpdesk@perusahaan.co.id` |

## 8. Jadwal otomatis

1. Buka `supabase/02-jadwal.sql`, ganti 3 nilai di bagian **ISI DI SINI**:
   - `function_url`: Project URL + `/functions/v1/mail-sync`
   - `anon_key`: kunci publik dari langkah 2.5
   - `cron_secret`: **sama persis** dengan `CRON_SECRET` di langkah 7
2. SQL Editor → tempel → **Run**.
3. Cek di **Integrations → Cron** atau jalankan `select * from cron.job;`. Harus ada 3 job.

Mulai sekarang:
- Eskalasi, peringatan SLA, tutup otomatis, dan ringkasan pagi berjalan **setiap 5 menit**.
- Email masuk dan keluar diproses **setiap menit**.

Setelah admin M365 selesai, ubah secret `MAIL_PROVIDER` menjadi `graph`.

> Selama `MAIL_PROVIDER=none`, notifikasi menumpuk di antrian. Bila tidak ingin email lama ikut terkirim saat email diaktifkan, jalankan dulu:
> `update public.email_outbox set status = 'failed', last_error = 'dilewati' where status = 'pending';`

## 9. Agar paket gratis Supabase tidak tertidur

Supabase gratis menghentikan sementara proyek yang tidak dipakai 7 hari, misalnya saat libur panjang. Repo ini punya workflow yang menyapa database tiap 2 hari:
1. Buka GitHub **Settings → Secrets and variables → Actions → Variables → New repository variable**.
2. Tambahkan `SUPABASE_URL` dan `SUPABASE_ANON_KEY`.

## 10. Uji coba sebelum diumumkan

- [ ] Login dengan Google dan Microsoft berhasil.
- [ ] Akun karyawan uji (bukan staf) membuat tiket → petugas di departemen terkait menerima email.
- [ ] Kirim email ke `helpdesk@perusahaan.co.id` dari Gmail pribadi → dalam 1–2 menit muncul sebagai tiket, dan pengirim menerima email konfirmasi bernomor tiket.
- [ ] Petugas membalas dari web → balasan sampai ke email pelapor. Pelapor membalas email itu → masuk ke tiket yang sama.
- [ ] Petugas *Tandai selesai* → pelapor membalas **SELESAI** → tiket tertutup.
- [ ] Coba eskalasi: sementara ubah SLA prioritas *Rendah* menjadi L1 = 0.5 jam dan L2 = 1 jam, buat tiket rendah, tunggu, lalu kembalikan nilainya.
- [ ] Kanban: geser kartu antar kolom.

## Bila ada masalah

| Gejala | Penyebab & solusi |
|---|---|
| Halaman "Belum dikonfigurasi" | `web/config.js` belum diisi, atau GitHub Pages belum selesai terbit (cek tab Actions). |
| Login kembali ke halaman login / "redirect_uri mismatch" | Alamat web belum ada di **Redirect URLs** Supabase, atau callback di Google/Microsoft tidak sama persis. |
| Login Microsoft: email kosong | Optional claim **email** belum ditambahkan di aplikasi *Helpdesk Login* (panduan admin B7). |
| Staf masuk sebagai Pelapor | Email di menu Pengguna berbeda dengan email akun yang dipakai login. Samakan, lalu login ulang. |
| Email tidak masuk menjadi tiket | Cek **Edge Functions → mail-sync → Logs**. "Graph 403" berarti izin admin belum berlaku (tunggu hingga 2 jam). "unauthorized" berarti `CRON_SECRET` berbeda dengan `cron_secret` di 02-jadwal.sql. |
| Email keluar tidak terkirim | `MAIL_PROVIDER` masih `none`. Status antrian: `select status, count(*) from email_outbox group by 1;` |
| Eskalasi tidak terjadi | Cek `select * from cron.job_run_details order by start_time desc limit 10;`, dan pastikan Supervisor/Manager departemen sudah diatur. |
| Proyek Supabase "paused" | Buka dashboard Supabase → **Restore project**, lalu isi variabel di langkah 9. |

## Batas paket gratis

| Layanan | Batas gratis | Perkiraan cukup untuk |
|---|---|---|
| Supabase database | 500 MB | ±50.000+ tiket (lampiran disimpan terpisah) |
| Supabase storage (lampiran) | 1 GB | ±1.000–3.000 foto |
| Supabase pengguna login | 50.000 per bulan | seluruh karyawan |
| Edge Function | 500.000 panggilan per bulan | dipakai ±45.000 per bulan |
| GitHub Pages & Actions | tanpa batas untuk repo publik | — |
| Microsoft Graph | memakai kotak M365 yang sudah ada | ±10.000 penerima/hari (batas Exchange) |

Bila lampiran mendekati 1 GB, hapus lampiran tiket lama di **Storage → attachments → folder `e/` dan `u/`**.

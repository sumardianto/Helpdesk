# Panduan untuk Admin Microsoft 365

**Untuk:** admin Microsoft 365 / Exchange Online perusahaan
**Dari:** tim Helpdesk
**Waktu:** ± 30–45 menit

Kami memasang aplikasi Helpdesk web yang perlu:

1. **Membaca** email yang masuk ke `helpdesk@perusahaan.co.id` agar email menjadi tiket.
2. **Mengirim** email dari `helpdesk@perusahaan.co.id`, yaitu notifikasi tiket ke karyawan.
3. Menyediakan tombol **"Masuk dengan Microsoft"** di halaman login (untuk akun Outlook/Microsoft pribadi maupun kantor).

Aksesnya dibatasi **hanya ke kotak `helpdesk@perusahaan.co.id`**. Kotak email lain tidak bisa dibaca atau dipakai untuk mengirim.

Mohon kirimkan kembali **5 nilai** yang ditandai 📋 kepada tim Helpdesk lewat jalur aman. Jangan kirim lewat email biasa atau chat grup.

---

## Bagian A — Aplikasi untuk email helpdesk

### A1. Daftarkan aplikasi
1. Buka **https://entra.microsoft.com** → **Identity** → **Applications** → **App registrations** → **New registration**.
2. Name: `Helpdesk Mail`.
3. Supported account types: **Accounts in this organizational directory only (Single tenant)**.
4. Redirect URI: kosongkan → **Register**.
5. Di halaman **Overview**, catat:
   - 📋 **Application (client) ID**
   - 📋 **Directory (tenant) ID**

### A2. Buat client secret
1. **Certificates & secrets** → **Client secrets** → **New client secret**.
2. Description `helpdesk`, Expires **24 months** → **Add**.
3. 📋 Salin kolom **Value**. Nilai ini hanya tampil sekali.

> Catat tanggal kedaluwarsa secret. Sebelum tanggal itu, buat secret baru dan kirim ke tim Helpdesk.

### A3. Beri izin hanya ke kotak helpdesk (RBAC for Applications)

Cara yang disarankan Microsoft adalah **Role Based Access Control for Applications** di Exchange Online. Dengan cara ini, izin **tidak** diberikan di halaman "API permissions" Entra, karena izin di sana berlaku untuk **semua** kotak email organisasi.

1. Buka **Enterprise applications** → cari `Helpdesk Mail` → catat **Application ID** dan **Object ID**. Object ID diambil dari halaman *Enterprise applications*, bukan dari *App registrations*.
2. Jalankan di PowerShell (perlu peran **Exchange Administrator** / **Organization Management**):

```powershell
Install-Module ExchangeOnlineManagement   # bila belum ada
Connect-ExchangeOnline

# Penunjuk ke aplikasi
New-ServicePrincipal -AppId <APPLICATION_ID> -ObjectId <OBJECT_ID_ENTERPRISE_APP> -DisplayName "Helpdesk Mail"

# Cakupan: hanya kotak helpdesk
New-ManagementScope -Name "Kotak Helpdesk" -RecipientRestrictionFilter "PrimarySmtpAddress -eq 'helpdesk@perusahaan.co.id'"

# Izin baca/tandai email & kirim email, terbatas pada cakupan di atas
New-ManagementRoleAssignment -App <APPLICATION_ID> -Role "Application Mail.ReadWrite" -CustomResourceScope "Kotak Helpdesk"
New-ManagementRoleAssignment -App <APPLICATION_ID> -Role "Application Mail.Send"      -CustomResourceScope "Kotak Helpdesk"

# Uji: harus InScope = True untuk kotak helpdesk ...
Test-ServicePrincipalAuthorization -Identity <APPLICATION_ID> -Resource helpdesk@perusahaan.co.id | Format-Table
# ... dan InScope = False untuk kotak lain
Test-ServicePrincipalAuthorization -Identity <APPLICATION_ID> -Resource direktur@perusahaan.co.id | Format-Table
```

3. Pastikan di **App registrations → Helpdesk Mail → API permissions** **tidak ada** izin `Mail.ReadWrite` / `Mail.Send` bertipe *Application* yang sudah diberi *admin consent*. Izin RBAC dan izin Entra digabungkan, jadi izin Entra yang tidak dibatasi akan membuka akses ke semua kotak.
4. Perubahan izin baru berlaku setelah **30 menit – 2 jam**.

> **Alternatif cepat (kurang aman):** beri izin Application `Mail.ReadWrite` dan `Mail.Send` di *API permissions* lalu **Grant admin consent**. Cara ini memberi akses ke semua kotak organisasi. Gunakan hanya bila RBAC tidak memungkinkan, dan batasi dengan `New-ApplicationAccessPolicy`.

### A4. Pastikan kotak helpdesk siap
- `helpdesk@perusahaan.co.id` boleh berupa **shared mailbox** (tanpa lisensi) atau user mailbox.
- Aplikasi membaca folder **Inbox** dan menandai email yang sudah diproses sebagai *sudah dibaca*. Jangan pasang aturan yang memindahkan email masuk ke folder lain.
- Bila ada filter spam ketat, izinkan alamat dari luar organisasi mengirim ke kotak ini, karena karyawan memakai Gmail/Outlook pribadi.

📋 **Nilai ke-4:** konfirmasi alamat kotak, yaitu `helpdesk@perusahaan.co.id`.

---

## Bagian B — Tombol "Masuk dengan Microsoft"

Tombol ini memungkinkan siapa pun dengan akun Microsoft (Outlook.com, Hotmail, atau akun kantor/sekolah) masuk ke Helpdesk. Aplikasi hanya membaca **nama dan email** orang yang login.

1. **App registrations** → **New registration**.
2. Name: `Helpdesk Login`.
3. Supported account types: **Accounts in any organizational directory and personal Microsoft accounts**.
4. Redirect URI: platform **Web**, isi dengan alamat yang diberikan tim Helpdesk, bentuknya
   `https://<kode-proyek>.supabase.co/auth/v1/callback` → **Register**.
5. Catat 📋 **Application (client) ID** milik aplikasi ini.
6. **Certificates & secrets** → **New client secret** → 📋 salin **Value**.
7. **Token configuration** → **Add optional claim** → Token type **ID** → centang **email** → **Add**. Bila ditanya, centang *Turn on the Microsoft Graph email permission*.
8. **API permissions** harus berisi izin **Delegated** `email`, `openid`, `profile` (Microsoft Graph). Izin ini tidak perlu admin consent.

---

## Ringkasan yang dikirim ke tim Helpdesk

| | Nilai |
|---|---|
| 1 | Directory (tenant) ID |
| 2 | Helpdesk Mail — Application (client) ID |
| 3 | Helpdesk Mail — Client secret **Value** (+ tanggal kedaluwarsa) |
| 4 | Alamat kotak: `helpdesk@perusahaan.co.id` |
| 5 | Helpdesk Login — Application (client) ID **dan** Client secret Value |

Referensi Microsoft: *Role Based Access Control for Applications in Exchange Online*
https://learn.microsoft.com/graph/auth-limit-mailbox-access

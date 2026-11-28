// =====================================================================
//  Konfigurasi Helpdesk Web — ISI 2 nilai dari Supabase:
//  Project Settings > Data API (Project URL) dan API Keys (anon / publishable key).
//  Kunci "anon" memang aman untuk publik: semua data dilindungi aturan database.
//  JANGAN pernah menaruh "service_role" / "secret" key di sini.
// =====================================================================
window.HELPDESK_CONFIG = {
  supabaseUrl: 'https://pmbypxpvgzjbqiyaxamk.supabase.co/rest/v1/',
  supabaseAnonKey: 'sb_publishable_kL4Onzc5owPFLU3FMIvlJQ_0UsqoiwW',
  appName: 'Helpdesk',                         // tampil di halaman login
  helpdeskEmail: 'helpdesk@perusahaan.co.id',  // ditampilkan sebagai alternatif melapor
  loginProviders: ['google'],         // 'google' = akun Google, 'azure' = akun Microsoft/Outlook
};

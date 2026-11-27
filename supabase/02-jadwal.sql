-- =====================================================================
--  Helpdesk Web — jadwal otomatis (jalankan SETELAH 01-setup.sql dan
--  setelah Edge Function "mail-sync" dibuat).
--
--  GANTI 3 nilai di bagian "ISI DI SINI" lalu Run di SQL Editor.
-- =====================================================================

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- ===================== ISI DI SINI =====================
insert into private.config (key, value) values
  -- Project Settings > Data API > Project URL, lalu tambahkan /functions/v1/mail-sync
  ('function_url', 'https://GANTI-PROJECT-REF.supabase.co/functions/v1/mail-sync'),
  -- Project Settings > API Keys > anon / publishable key
  ('anon_key',     'GANTI-DENGAN-ANON-KEY'),
  -- Teks acak bebas; harus SAMA dengan secret CRON_SECRET di Edge Function
  ('cron_secret',  'GANTI-DENGAN-TEKS-ACAK-PANJANG')
on conflict (key) do update set value = excluded.value;
-- =======================================================

create or replace function private.call_mail_sync() returns bigint language plpgsql security definer
set search_path = public, private as $$
declare v_url text; v_key text; v_secret text;
begin
  select value into v_url from private.config where key = 'function_url';
  select value into v_key from private.config where key = 'anon_key';
  select value into v_secret from private.config where key = 'cron_secret';
  if v_url is null or v_url like '%GANTI%' then return null; end if;
  return net.http_post(
    url := v_url,
    headers := jsonb_build_object('Content-Type', 'application/json', 'Authorization', 'Bearer ' || v_key, 'apikey', v_key, 'x-cron-secret', v_secret),
    body := '{}'::jsonb,
    timeout_milliseconds := 60000);
end $$;
revoke execute on function private.call_mail_sync() from public;

-- Eskalasi, peringatan SLA, tutup otomatis & ringkasan pagi: setiap 5 menit
select cron.schedule('helpdesk-jobs', '*/5 * * * *', $$select private.run_jobs()$$);

-- Ambil email masuk & kirim email keluar: setiap menit
select cron.schedule('helpdesk-mail', '* * * * *', $$select private.call_mail_sync()$$);

-- Bersih-bersih agar database gratis 500 MB tidak penuh
select cron.schedule('helpdesk-cleanup', '30 2 * * *', $$
  delete from cron.job_run_details where end_time < now() - interval '3 days';
  delete from public.email_outbox where status = 'sent' and sent_at < now() - interval '60 days';
  delete from net._http_response where created < now() - interval '1 day';
$$);

-- Cek: select * from cron.job;   Riwayat: select * from cron.job_run_details order by start_time desc limit 20;

-- Data contoh untuk uji tampilan (hanya di database uji lokal). Waktu "sekarang" = Jum 27 Nov 2026 10.30 WIB
\set ON_ERROR_STOP 1
\set QUIET 1
select private.make_admin('admin@perusahaan.co.id', 'Admin Helpdesk') \g /dev/null

do $$
declare
  staff text[][] := array[
    ['rina.wulandari@outlook.com','Rina Wulandari','manager','1'], ['budi.santoso@gmail.com','Budi Santoso','supervisor','1'],
    ['dewi.lestari@gmail.com','Dewi Lestari','agent','1'], ['fajar.nugroho@outlook.com','Fajar Nugroho','agent','1'],
    ['sari.puspita@gmail.com','Sari Puspita','supervisor','2'], ['tono.wijaya@gmail.com','Tono Wijaya','agent','2'],
    ['lina.marlina@gmail.com','Lina Marlina','supervisor','3'], ['yoga.pratama@outlook.com','Yoga Pratama','agent','3']];
  people text[][] := array[['andi.saputra@gmail.com','Andi Saputra'],['maya.sari@gmail.com','Maya Sari'],['siti.aminah@yahoo.com','Siti Aminah'],
    ['bayu.aji@outlook.com','Bayu Aji'],['rani.oktavia@gmail.com','Rani Oktavia'],['dimas.prakoso@gmail.com','Dimas Prakoso'],
    ['hana.pertiwi@gmail.com','Hana Pertiwi'],['agus.salim@outlook.com','Agus Salim'],['nina.kartika@gmail.com','Nina Kartika'],['yudi.f@gmail.com','Yudi Firmansyah']];
  subj text[] := array[null,'Laptop lambat saat membuka aplikasi','WiFi sering terputus di ruang rapat','Akun email terkunci','Error saat input PO di ERP',
    'Printer tidak terdeteksi','Permintaan akses folder bersama','Saldo cuti tidak sesuai','Lampu ruangan mati','Status reimburse belum berubah','Potongan BPJS di slip tidak sesuai'];
  i int; d date; k int; n int; ts timestamptz; p public.profiles; a public.profiles; t public.tickets; cat int; seed float := 0.42;
  rnd float;
begin
  for i in 1..array_length(staff, 1) loop
    insert into auth.users (email, raw_user_meta_data) values (staff[i][1], jsonb_build_object('full_name', staff[i][2]));
    update public.profiles set name = staff[i][2], role = staff[i][3], department_id = staff[i][4]::bigint where email = staff[i][1];
  end loop;
  insert into auth.users (email) values ('admin@perusahaan.co.id');
  update public.departments set supervisor_id = (select id from public.profiles where email = 'budi.santoso@gmail.com'), manager_id = (select id from public.profiles where email = 'rina.wulandari@outlook.com') where id = 1;
  update public.departments set supervisor_id = (select id from public.profiles where email = 'sari.puspita@gmail.com'), manager_id = (select id from public.profiles where email = 'rina.wulandari@outlook.com') where id = 2;
  update public.departments set supervisor_id = (select id from public.profiles where email = 'lina.marlina@gmail.com'), manager_id = (select id from public.profiles where email = 'rina.wulandari@outlook.com') where id = 3;
  for i in 1..array_length(people, 1) loop
    insert into auth.users (email, raw_user_meta_data) values (people[i][1], jsonb_build_object('full_name', people[i][2]));
  end loop;
  update public.settings set value = 'Helpdesk PT Maju Bersama' where key = 'app_name';
  update public.settings set value = 'https://helpdesk.perusahaan.co.id' where key = 'app_url';

  -- Riwayat 3 minggu: dibuat, direspon, selesai, dinilai
  perform setseed(seed);
  for d in select g::date from generate_series(date '2026-11-05', date '2026-11-26', interval '1 day') g loop
    continue when extract(dow from d) in (0, 6);
    n := 2 + floor(random() * 3)::int;
    for k in 1..n loop
      ts := (d + time '08:30' + make_interval(mins => floor(random() * 420)::int)) at time zone 'Asia/Jakarta';
      cat := case when random() < 0.65 then 1 + floor(random() * 5)::int else 7 + floor(random() * 4)::int end;
      perform set_config('app.now', ts::text, true);
      i := 1 + floor(random() * 10)::int;
      select * into p from public.profiles where email = people[i][1];
      t := private.create_ticket_core(p, cat, subj[cat + 1], subj[cat + 1] || '. Mohon dibantu.', null, case when random() < 0.25 then 'email' else 'web' end, '[]', p.id);
      continue when t.assignee_id is null or d >= date '2026-11-25';
      select * into a from public.profiles where id = t.assignee_id;
      perform set_config('app.now', (ts + make_interval(mins => 20 + floor(random() * 200)::int))::text, true);
      perform private.agent_message(t, a, 'Baik, sedang kami cek.', false, '[]', 'web');
      perform set_config('app.now', (ts + make_interval(hours => 2 + floor(random() * 30)::int))::text, true);
      perform private.change_ticket(t.id, a, 'resolved', null, null, false, null, 'Sudah ditangani.');
      update public.tickets set status = 'closed', closed_at = private.app_now() + interval '2 hours',
             csat_score = case when random() < 0.8 then 5 - floor(random() * 2)::int else 3 end where id = t.id;
    end loop;
  end loop;

  -- Tiket aktif hari ini dengan berbagai kondisi
  perform set_config('app.now', '2026-11-25 09:10+07', true);
  select * into p from public.profiles where email = 'andi.saputra@gmail.com';
  t := private.create_ticket_core(p, 4, 'ERP error "Period locked" saat posting jurnal akhir bulan', 'Setiap posting jurnal muncul pesan "Period locked" padahal periode November belum ditutup. Tim akunting tidak bisa closing.', null, 'web', '[]', p.id);
  perform set_config('app.now', '2026-11-24 14:00+07', true);
  select * into p from public.profiles where email = 'siti.aminah@yahoo.com';
  t := private.create_ticket_core(p, 10, 'Slip gaji Oktober belum muncul di portal', 'Slip gaji bulan Oktober belum ada di portal karyawan. Saya perlu untuk pengajuan KPR.', null, 'email', '[]', p.id);
  select * into a from public.profiles where id = t.assignee_id;
  if a.id is null then
    select * into a from public.profiles where email = 'yoga.pratama@outlook.com';
    perform private.change_ticket(t.id, (select x from public.profiles x where email = 'lina.marlina@gmail.com'), null, null, a.id, false, null, null);
  end if;
  perform set_config('app.now', '2026-11-24 15:30+07', true);
  perform private.agent_message((select x from public.tickets x where id = t.id), a, 'Sedang kami cek ke tim payroll ya Bu.', false, '[]', 'web');
  perform set_config('app.now', '2026-11-25 09:00+07', true);
  perform private.requester_message((select x from public.tickets x where id = t.id), p, 'Pak, sudah ada kabar? Besok berkas KPR harus masuk.', '[]', 'email');

  perform set_config('app.now', '2026-11-26 14:00+07', true);
  select * into p from public.profiles where email = 'maya.sari@gmail.com';
  t := private.create_ticket_core(p, 1, 'Laptop tidak bisa booting setelah update', 'Laptop Dell lantai 4 hanya menampilkan logo lalu mati sendiri setelah update Windows tadi pagi.', null, 'web', '[]', p.id);
  select * into a from public.profiles where id = t.assignee_id;
  perform set_config('app.now', '2026-11-26 14:40+07', true);
  perform private.agent_message(t, a, 'Bu Maya, silakan bawa laptopnya ke ruang IT lantai 2 jam 15.00.', false, '[]', 'web');

  perform set_config('app.now', '2026-11-26 16:00+07', true);
  select * into p from public.profiles where email = 'bayu.aji@outlook.com';
  t := private.create_ticket_core(p, 5, 'Printer lantai 2 macet, kertas tersangkut', 'Printer di dekat pantry lantai 2 macet terus, lampu oranye berkedip.', null, 'web', '[]', p.id);
  perform set_config('app.now', '2026-11-27 08:15+07', true);
  select * into p from public.profiles where email = 'rani.oktavia@gmail.com';
  t := private.create_ticket_core(p, 2, 'Internet lantai 5 putus total', 'Seluruh lantai 5 (± 60 orang) tidak ada internet sejak 08.00, termasuk tim call center.', 'critical', 'web', '[]', p.id);
  perform set_config('app.now', '2026-11-27 09:40+07', true);
  select * into p from public.profiles where email = 'dimas.prakoso@gmail.com';
  t := private.create_ticket_core(p, 3, 'Tidak bisa login VPN dari rumah', 'VPN gagal tersambung sejak pagi, muncul "authentication failed" padahal password benar.', null, 'email', '[]', p.id);
  perform set_config('app.now', '2026-11-26 10:00+07', true);
  select * into p from public.profiles where email = 'hana.pertiwi@gmail.com';
  t := private.create_ticket_core(p, 9, 'Pengajuan reimburse ditolak sistem', 'Reimburse perjalanan dinas Surabaya ditolak dengan pesan "nota tidak valid".', null, 'web', '[]', p.id);
  if t.assignee_id is not null then
    select * into a from public.profiles where id = t.assignee_id;
    perform set_config('app.now', '2026-11-26 11:00+07', true);
    perform private.change_ticket(t.id, a, 'pending_user', null, null, false, null, 'Mohon lampirkan foto nota asli, nota yang terunggah buram.');
  end if;
  perform set_config('app.now', '2026-11-25 13:00+07', true);
  select * into p from public.profiles where email = 'agus.salim@outlook.com';
  t := private.create_ticket_core(p, 8, 'AC ruang meeting 3 bocor', 'Air menetes dari AC ruang meeting 3, lantai jadi licin.', null, 'web', '[]', p.id);
  select * into a from public.profiles where id = t.assignee_id;
  perform set_config('app.now', '2026-11-25 14:00+07', true);
  perform private.agent_message(t, a, 'Teknisi AC dijadwalkan besok pagi.', false, '[]', 'web');
  perform set_config('app.now', '2026-11-26 16:00+07', true);
  perform private.change_ticket(t.id, a, 'resolved', null, null, false, null, 'Pipa pembuangan AC sudah diganti.');

  -- Jalankan job seperti cron hingga "sekarang" agar eskalasi terbentuk
  for ts in select g from generate_series(timestamptz '2026-11-24 14:00+07', timestamptz '2026-11-27 10:30+07', interval '15 minutes') g loop
    perform set_config('app.now', ts::text, true);
    perform private.run_escalations();
  end loop;
  update public.email_outbox set status = 'sent', sent_at = now();
end $$;
\echo 'data contoh dimuat'

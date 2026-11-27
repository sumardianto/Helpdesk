-- Uji alur lengkap di database lokal. Jalankan: ./test/run-db-test.sh
\set ON_ERROR_STOP 1
\set QUIET 1
select set_config('app.now', '2026-11-10 09:00+07', false);

-- ---------------------------------------------------------------- 1. akses & admin pertama
do $$ begin
  assert test.anon('public.app_bootstrap()') like '%permission denied%', 'anon tidak boleh memanggil RPC';
  assert test.err('orang@gmail.com', 'public.app_bootstrap()') is null, 'pengguna baru bisa bootstrap';
  assert (select role from public.profiles where email = 'orang@gmail.com') = 'requester', 'pengguna baru otomatis pelapor';
end $$;

select private.make_admin('admin@kantor.test', 'Admin Kantor');
do $$ declare j jsonb; begin
  j := test.call('admin@kantor.test', 'public.app_bootstrap()');
  assert j->'me'->>'role' = 'admin', 'admin terhubung setelah login';
  assert jsonb_array_length(j->'categories') = 10, 'kategori awal';
  assert (select auth_user_id from public.profiles where email = 'admin@kantor.test') is not null, 'auth terhubung ke profil';
end $$;

-- Tabel tidak bisa diakses langsung
do $$ declare e text; begin
  begin
    perform set_config('request.jwt.claims', '{"role":"authenticated"}', true);
    set local role authenticated;
    perform * from public.tickets;
    reset role;
    assert false, 'tabel seharusnya tertutup';
  exception when insufficient_privilege then e := sqlerrm; end;
  reset role;
  assert e like '%permission denied%';
end $$;

-- ---------------------------------------------------------------- 2. staf
do $$ declare j jsonb; begin
  j := test.call('admin@kantor.test', $q$public.admin_save_user(null, 'Dewi@Kantor.test', 'Dewi Agen', '0811', 'agent', 1)$q$);
  assert j->>'email' = 'dewi@kantor.test', 'email disimpan huruf kecil';
  perform test.call('admin@kantor.test', $q$public.admin_save_user(null, 'fajar@kantor.test', 'Fajar Agen', null, 'agent', 1)$q$);
  perform test.call('admin@kantor.test', $q$public.admin_save_user(null, 'budi@kantor.test', 'Budi Supervisor', null, 'supervisor', 1)$q$);
  perform test.call('admin@kantor.test', $q$public.admin_save_user(null, 'rina@kantor.test', 'Rina Manager', null, 'manager', 1)$q$);
  perform test.call('admin@kantor.test', format($q$public.admin_save_department(1, 'IT Support', '%s', '%s')$q$,
    (select id from public.profiles where email = 'budi@kantor.test'), (select id from public.profiles where email = 'rina@kantor.test')));
  assert test.err('admin@kantor.test', $q$public.admin_save_user(null, null, 'Tanpa Email', null, 'agent', 1)$q$) like '%wajib memiliki email%';
  assert test.err('budi@kantor.test', $q$public.admin_save_department(1, 'X', null, null)$q$) like '%tidak memiliki akses%', 'supervisor bukan admin';
  -- Staf login belakangan -> profil yang sudah didaftarkan admin terhubung
  j := test.call('dewi@kantor.test', 'public.app_bootstrap()');
  assert j->'me'->>'role' = 'agent' and jsonb_array_length(j->'staff') >= 5 and jsonb_array_length(j->'canned') = 4;
  perform test.call('fajar@kantor.test', 'public.app_bootstrap()');
  perform test.call('budi@kantor.test', 'public.app_bootstrap()');
  perform test.call('rina@kantor.test', 'public.app_bootstrap()');
end $$;

-- ---------------------------------------------------------------- 3. pelapor membuat tiket
do $$ declare j jsonb; k jsonb; begin
  k := test.call('andi@gmail.com', $q$public.suggest_kb('wifi kantor tidak bisa konek dari pagi')$q$);
  assert k->0->>'title' = 'WiFi kantor tidak bisa tersambung', 'saran FAQ: ' || k::text;
  assert test.err('andi@gmail.com', $q$public.create_ticket(2, 'abc')$q$) like '%minimal 5%';
  assert test.err('andi@gmail.com', $q$public.create_ticket(2, 'WiFi putus', null, null, '[{"path":"u/orang-lain/x.png"}]')$q$) like '%Lampiran tidak valid%';
  assert test.err('andi@gmail.com', $q$public.create_ticket(2, 'WiFi putus', null, null, '[]', 'x@y.z', 'X')$q$) like '%Hanya petugas%';

  j := test.call('andi@gmail.com', format($q$public.create_ticket(2, 'WiFi lantai 3 putus sejak pagi, tidak bisa konek', null, 'critical',
        '[{"path":"u/%s/foto.png","name":"foto.png","size":1200,"type":"image/png"}]')$q$,
        (select id from auth.users where email = 'andi@gmail.com')));
  assert j->>'priority' = 'high', 'pelapor tidak bisa memilih prioritas: ' || (j->>'priority');
  assert j->>'status' = 'assigned' and j->>'assignee_name' = 'Dewi Agen', 'ditugaskan ke Dewi: ' || j::text;
  assert j->>'code' = 'TKT-2611-00001', j->>'code';
  assert (j->>'due_response_at')::timestamptz = '2026-11-10 13:00+07', 'target respon 4 jam kerja';
  assert (j->>'due_resolution_at')::timestamptz = '2026-11-12 09:00+07', 'target selesai 18 jam kerja';
  assert (select count(*) from public.email_outbox where to_email = 'andi@gmail.com' and kind = 'created') = 1, 'email konfirmasi ke pelapor';
  assert (select count(*) from public.email_outbox where to_email = 'dewi@kantor.test' and kind = 'assigned') = 1, 'email ke petugas';
  assert (select html from public.email_outbox where kind = 'created') like '%TKT-2611-00001%';
end $$;

do $$ declare j jsonb; begin
  j := test.call('andi@gmail.com', $q$public.list_tickets('active')$q$);
  assert jsonb_array_length(j) = 1;
  assert jsonb_array_length(test.call('orang@gmail.com', $q$public.list_tickets('all')$q$)) = 0, 'pelapor lain tidak melihat tiket Andi';
  assert test.err('orang@gmail.com', 'public.get_ticket(1)') like '%tidak ditemukan%';
  assert test.err('andi@gmail.com', $q$public.update_ticket(1, 'resolved')$q$) like '%Hanya petugas%';
  -- Lampiran: pemilik & petugas boleh baca, orang lain tidak
  assert test.call('dewi@kantor.test', format($q$private.can_read_attachment('u/%s/foto.png')$q$, (select id from auth.users where email = 'andi@gmail.com')))::boolean;
  assert not test.call('orang@gmail.com', format($q$private.can_read_attachment('u/%s/foto.png')$q$, (select id from auth.users where email = 'andi@gmail.com')))::boolean;
  -- Tiket kedua untuk departemen yang sama: Fajar (beban lebih ringan)
  j := test.call('andi@gmail.com', $q$public.create_ticket(5, 'Printer lantai 2 macet kertas tersangkut')$q$);
  assert j->>'assignee_name' = 'Fajar Agen', 'beban terendah: ' || (j->>'assignee_name');
end $$;

-- ---------------------------------------------------------------- 4. eskalasi
select set_config('app.now', '2026-11-11 08:59+07', false);
do $$ declare j jsonb; begin
  j := private.run_jobs();
  assert (j->>'escalations')::int = 0, 'belum 9 jam kerja';
  assert (j->>'digests')::int = 2, 'ringkasan pagi ke supervisor & manager IT: ' || j::text;
end $$;
select set_config('app.now', '2026-11-11 09:01+07', false);
do $$ declare j jsonb; begin
  j := private.run_jobs();
  assert (j->>'escalations')::int = 1, 'L1 tiket 1 (tinggi): ' || j::text;
  assert (select escalation_level from public.tickets where id = 1) = 1;
  assert (select subject from public.email_outbox where to_email = 'budi@kantor.test' and kind = 'escalation') like '[ESKALASI L1] [TKT-2611-00001]%';
  assert exists (select 1 from public.email_outbox where to_email = 'andi@gmail.com' and kind = 'escalation_requester');
  assert exists (select 1 from public.email_outbox where to_email = 'dewi@kantor.test' and kind = 'escalation_assignee');
  assert (select reason from public.escalations where level = 1) = 'Belum ada respon pertama selama 1 hari kerja';
  assert (j->>'digests')::int = 0, 'ringkasan hanya sekali sehari';
end $$;
select set_config('app.now', '2026-11-12 09:01+07', false);
do $$ declare j jsonb; begin
  j := private.run_jobs();
  assert (select escalation_level from public.tickets where id = 1) = 2, 'L2';
  assert exists (select 1 from public.email_outbox where to_email = 'rina@kantor.test' and kind = 'escalation');
  assert (private.run_jobs()->>'escalations')::int = 0, 'tidak dobel';
  assert (select sla_warning_sent from public.tickets where id = 1), 'peringatan SLA terkirim';
  -- Dashboard & daftar eskalasi
  j := test.call('budi@kantor.test', 'public.dashboard()');
  assert (j->'kpi'->>'escalated')::int >= 1 and jsonb_array_length(j->'trend') = 14, j->'kpi'::text;
  j := test.call('budi@kantor.test', 'public.list_escalations()');
  assert jsonb_array_length(j) = 2;
  assert test.err('dewi@kantor.test', 'public.list_escalations()') like '%Hanya untuk atasan%';
  j := test.call('budi@kantor.test', format('public.ack_escalation(%s)', (select id from public.escalations where level = 1)));
  assert (select acknowledged_by from public.escalations where level = 1) = (select id from public.profiles where email = 'budi@kantor.test');
  j := test.call('dewi@kantor.test', $q$public.list_tickets('escalated')$q$);
  assert jsonb_array_length(j) = 1 and (j->0->>'waiting_hours')::numeric between 18 and 18.1, j->0->>'waiting_hours';
end $$;

-- ---------------------------------------------------------------- 5. follow-up petugas
select set_config('app.now', '2026-11-12 09:30+07', false);
do $$ declare j jsonb; begin
  j := test.call('dewi@kantor.test', $q$public.reply_ticket(1, 'Sedang kami cek ke lantai 3')$q$);
  assert j->>'status' = 'in_progress' and j->>'awaiting_since' is null and (j->>'escalation_level')::int = 0;
  assert (select count(*) from public.escalations where resolved_at is null) = 0, 'eskalasi selesai saat petugas membalas';
  assert exists (select 1 from public.email_outbox where to_email = 'andi@gmail.com' and kind = 'agent_reply');
  perform test.call('dewi@kantor.test', $q$public.reply_ticket(1, 'switch rusak, perlu diganti', true)$q$);
  j := test.call('andi@gmail.com', 'public.get_ticket(1)');
  assert jsonb_array_length(j->'messages') = 2, 'catatan internal tersembunyi bagi pelapor';
  assert jsonb_array_length(j->'events') = 0, 'riwayat internal tidak ditampilkan ke pelapor';
  j := test.call('dewi@kantor.test', 'public.get_ticket(1)');
  assert jsonb_array_length(j->'messages') = 3 and (j->>'can_manage')::boolean;
  -- Pelapor membalas -> kembali menunggu petugas
  perform test.call('dewi@kantor.test', $q$public.update_ticket(1, 'pending_user', null, null, false, null, 'Mohon kirim foto lampu switch')$q$);
  assert (select status from public.tickets where id = 1) = 'pending_user';
  perform test.call('andi@gmail.com', $q$public.reply_ticket(1, 'Lampunya oranye berkedip')$q$);
  assert (select status from public.tickets where id = 1) = 'in_progress';
  assert (select awaiting_since from public.tickets where id = 1) is not null;
  assert exists (select 1 from public.email_outbox where to_email = 'dewi@kantor.test' and kind = 'requester_reply');
end $$;

-- ---------------------------------------------------------------- 6. pengalihan
do $$ declare j jsonb; begin
  assert test.err('fajar@kantor.test', format($q$public.update_ticket(2, null, null, '%s')$q$,
    (select id from public.profiles where email = 'dewi@kantor.test'))) like '%Hanya atasan%';
  j := test.call('budi@kantor.test', format($q$public.update_ticket(2, null, null, '%s')$q$,
    (select id from public.profiles where email = 'dewi@kantor.test')));
  assert j->>'assignee_name' = 'Dewi Agen';
  assert exists (select 1 from public.email_outbox where to_email = 'dewi@kantor.test' and kind = 'reassigned');
  -- Pindah kategori ke Finance (belum ada petugas) -> tanpa petugas
  j := test.call('budi@kantor.test', 'public.update_ticket(2, null, null, null, false, 9)');
  assert j->>'department_name' = 'Finance' and j->>'assignee_id' is null, j::text;
  -- Kanban: geser ke Ditugaskan tanpa petugas -> otomatis diambil oleh yang menggeser
  j := test.call('rina@kantor.test', $q$public.update_ticket(2, 'assigned')$q$);
  assert j->>'assignee_name' = 'Rina Manager' and j->>'status' = 'assigned';
end $$;

-- ---------------------------------------------------------------- 7. selesai, konfirmasi via email, nilai
select set_config('app.now', '2026-11-12 14:00+07', false);
do $$ declare j jsonb; begin
  j := test.call('dewi@kantor.test', $q$public.update_ticket(1, 'resolved', null, null, false, null, 'Switch sudah diganti')$q$);
  assert j->>'status' = 'resolved';
  assert (select html from public.email_outbox where kind = 'resolved') like '%SELESAI%';
  assert test.err(null, $q$public.email_inbound('andi@gmail.com', 'Andi', 'RE: [TKT-2611-00001] WiFi', 'Selesai, terima kasih banyak', '<m1@x>')$q$) is null;
  assert (select status from public.tickets where id = 1) = 'closed', 'ditutup lewat balasan email';
  j := test.call('andi@gmail.com', $q$public.rate_ticket(1, 5, 'Cepat')$q$);
  assert (j->>'csat_score')::int = 5;
end $$;

-- ---------------------------------------------------------------- 8. email masuk
do $$ declare j jsonb; begin
  assert test.err('andi@gmail.com', $q$public.email_inbound('x@y.z', 'X', 's', 'body body', 'm')$q$) is not null, 'email_inbound hanya service role';
  j := test.service($q$public.email_inbound('Tamu@Yahoo.com', 'Tamu Luar', 'Laptop mati total', 'Laptop saya tidak mau menyala sejak kemarin', '<m2@x>')$q$);
  assert j->>'action' = 'created', j::text;
  assert (select category_id from public.tickets where code = j->>'code') = (select id from public.categories where name = 'Lainnya');
  assert (select assignee_id from public.tickets where code = j->>'code') is not null, 'email masuk ditugaskan otomatis';
  assert (select email from public.profiles where name = 'Tamu Luar') = 'tamu@yahoo.com';
  j := test.service($q$public.email_inbound('tamu@yahoo.com', 'Tamu', 'Laptop mati total', 'dobel', '<m2@x>')$q$);
  assert j->>'reason' = 'duplicate';
  j := test.service($q$public.email_inbound('helpdesk@perusahaan.co.id', 'HD', 'loop', 'loop loop', '<m3@x>')$q$);
  assert j->>'reason' = 'self';
  -- Balasan ke tiket yang sudah ditutup -> tiket lanjutan
  j := test.service($q$public.email_inbound('andi@gmail.com', 'Andi', 'Re: [TKT-2611-00001] WiFi', 'WiFi putus lagi hari ini', '<m4@x>')$q$);
  assert j->>'action' = 'created' and (select subject from public.tickets where code = j->>'code') like 'Lanjutan TKT-2611-00001%', j::text;
  -- Petugas membalas lewat email
  j := test.service(format($q$public.email_inbound('dewi@kantor.test', 'Dewi', 'Re: [%s] x', 'Kami cek besok pagi', '<m5@x>')$q$, j->>'code'));
  assert j->>'action' = 'agent_reply', j::text;
  -- Blokir spam
  perform test.call('budi@kantor.test', $q$public.block_email('spam@iklan.com', 'spam')$q$);
  j := test.service($q$public.email_inbound('spam@iklan.com', 'Promo', 'Diskon', 'Beli sekarang juga', '<m6@x>')$q$);
  assert j->>'reason' = 'blocked';
end $$;

-- ---------------------------------------------------------------- 9. tutup otomatis, batal, antrian email
do $$ declare j jsonb; v_id bigint; begin
  v_id := (test.call('andi@gmail.com', $q$public.create_ticket(1, 'Keyboard laptop beberapa tombol mati')$q$)->>'id')::bigint;
  perform test.call('fajar@kantor.test', format($q$public.update_ticket(%s, 'resolved')$q$, v_id));
  perform set_config('app.now', '2026-11-15 14:01+07', false);
  assert (private.run_jobs()->>'auto_closed')::int = 1, 'tutup otomatis setelah 72 jam';
  v_id := (test.call('andi@gmail.com', $q$public.create_ticket(3, 'Akun email terkunci setelah salah password')$q$)->>'id')::bigint;
  j := test.call('andi@gmail.com', format('public.cancel_ticket(%s)', v_id));
  assert j->>'status' = 'cancelled', 'batal: ' || (j->>'status');
  j := test.call('rina@kantor.test', $q$public.list_tickets('kanban')$q$);
  assert jsonb_array_length(j) >= 3, 'kanban: ' || jsonb_array_length(j);

  assert test.err('andi@gmail.com', 'public.mail_claim(5)') is not null, 'antrian email tertutup untuk pengguna';
  j := test.service('public.mail_claim(5)');
  assert jsonb_array_length(j) = 5 and j->0->>'status' = 'sending', j::text;
  perform test.service(format('public.mail_mark(%s, true)', j->0->>'id'));
  perform test.service(format($q$public.mail_mark(%s, false, 'timeout')$q$, j->1->>'id'));
  assert (select status from public.email_outbox where id = (j->0->>'id')::bigint) = 'sent';
  assert (select status from public.email_outbox where id = (j->1->>'id')::bigint) = 'pending', 'gagal sekali -> dicoba lagi';
end $$;

-- ---------------------------------------------------------------- 10. pengaturan & master data
do $$ declare j jsonb; begin
  assert test.err('admin@kantor.test', 'public.admin_save_sla(''high'', 4, 18, 9, 5, true)') like '%L2 harus lebih besar%';
  j := test.call('admin@kantor.test', $q$public.admin_save_settings('{"app_name":"Helpdesk PT Maju","app_url":"https://helpdesk.perusahaan.co.id"}')$q$);
  assert j->>'app_name' = 'Helpdesk PT Maju';
  assert test.err('admin@kantor.test', $q$public.admin_save_settings('{"timezone":"UTC"}')$q$) like '%tidak dikenal%';
  j := test.call('budi@kantor.test', $q$public.save_announcement('Gangguan email', 'Email lambat sampai 15.00', 1, true)$q$);
  assert (j->>'broadcast_to')::int >= 5, 'siaran: ' || (j->>'broadcast_to');
  assert jsonb_array_length(test.call('andi@gmail.com', 'public.app_bootstrap()')->'announcements') = 1;
  assert test.err('admin@kantor.test', format($q$public.admin_save_user('%s', 'admin@kantor.test', 'Admin', null, 'agent', 1)$q$,
    (select id from public.profiles where email = 'admin@kantor.test'))) like '%admin terakhir%';
  j := test.call('budi@kantor.test', 'public.export_tickets(90)');
  assert jsonb_array_length(j) = 5, 'ekspor departemen IT: ' || jsonb_array_length(j);
  perform test.call('dewi@kantor.test', 'public.set_my_availability(false)');
  assert not (select is_available from public.profiles where email = 'dewi@kantor.test');
end $$;

\echo 'SEMUA UJI DATABASE LULUS'

-- =====================================================================
--  Helpdesk Web — database Supabase
--  Jalankan SEKALI di Supabase: menu SQL Editor -> New query -> tempel
--  seluruh isi file ini -> Run.
--
--  Semua logika tiket (SLA, penugasan, eskalasi, email) ada di database,
--  sehingga tampilan web cukup halaman statis di GitHub Pages.
-- =====================================================================

create extension if not exists pgcrypto;

create schema if not exists private;          -- tidak terbuka lewat API
revoke all on schema private from public;

-- ---------------------------------------------------------------------
--  Tabel
-- ---------------------------------------------------------------------
create table public.settings (
  key   text primary key,
  value text not null
);

create table private.config (                 -- rahasia: alamat & kunci job email
  key   text primary key,
  value text not null
);

create table public.departments (
  id            bigint generated always as identity primary key,
  name          text not null unique,
  supervisor_id uuid,                         -- penerima eskalasi L1
  manager_id    uuid,                         -- penerima eskalasi L2
  created_at    timestamptz not null default now()
);

create table public.profiles (
  id               uuid primary key default gen_random_uuid(),
  auth_user_id     uuid unique,               -- terisi saat orang ini login dengan Google/Microsoft
  email            text unique check (email = lower(email)),
  name             text not null,
  phone            text,
  role             text not null default 'requester'
                   check (role in ('requester','agent','supervisor','manager','admin')),
  department_id    bigint references public.departments(id) on delete set null,
  is_active        boolean not null default true,
  is_available     boolean not null default true,   -- false = cuti, tidak ditugaskan otomatis
  is_blocked       boolean not null default false,  -- pelapor spam
  max_open_tickets int not null default 25,
  created_at       timestamptz not null default now(),
  last_seen_at     timestamptz
);
create index on public.profiles (phone);

alter table public.departments
  add foreign key (supervisor_id) references public.profiles(id) on delete set null,
  add foreign key (manager_id)    references public.profiles(id) on delete set null;

create table public.categories (
  id               bigint generated always as identity primary key,
  name             text not null,
  department_id    bigint not null references public.departments(id),
  default_priority text not null default 'medium' check (default_priority in ('low','medium','high','critical')),
  sort_order       int not null default 0,
  is_active        boolean not null default true
);

create table public.sla_policies (
  priority           text primary key check (priority in ('low','medium','high','critical')),
  response_hours     numeric not null check (response_hours > 0),
  resolution_hours   numeric not null check (resolution_hours > 0),
  escalate_l1_hours  numeric not null check (escalate_l1_hours > 0),
  escalate_l2_hours  numeric not null,
  use_business_hours boolean not null default true,
  check (escalate_l2_hours > escalate_l1_hours)
);

create table public.holidays (
  holiday_date date primary key,
  name         text not null
);

create sequence public.ticket_seq;

create table public.tickets (
  id                bigint generated always as identity primary key,
  code              text not null unique,
  requester_id      uuid not null references public.profiles(id),
  category_id       bigint references public.categories(id),
  department_id     bigint references public.departments(id),
  assignee_id       uuid references public.profiles(id),
  subject           text not null,
  description       text not null,
  status            text not null default 'open'
                    check (status in ('open','assigned','in_progress','pending_user','resolved','closed','cancelled')),
  priority          text not null default 'medium' check (priority in ('low','medium','high','critical')),
  channel           text not null default 'web' check (channel in ('web','email','phone','walkin')),
  escalation_level  int not null default 0,
  awaiting_since    timestamptz,               -- sejak dibuat / pelapor membalas; null = petugas sudah membalas
  first_response_at timestamptz,
  due_response_at   timestamptz,
  due_resolution_at timestamptz,
  sla_warning_sent  boolean not null default false,
  resolved_at       timestamptz,
  closed_at         timestamptz,
  reopen_count      int not null default 0,
  csat_score        int check (csat_score between 1 and 5),
  csat_comment      text,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
create index on public.tickets (status);
create index on public.tickets (assignee_id);
create index on public.tickets (department_id);
create index on public.tickets (requester_id);

create table public.ticket_messages (
  id               bigint generated always as identity primary key,
  ticket_id        bigint not null references public.tickets(id) on delete cascade,
  author_id        uuid references public.profiles(id),
  author_type      text not null check (author_type in ('requester','agent','system')),
  body             text not null default '',
  is_internal      boolean not null default false,
  attachments      jsonb not null default '[]',   -- [{path, name, size, type}]
  source           text not null default 'web',   -- web | email
  email_message_id text unique,
  created_at       timestamptz not null default now()
);
create index on public.ticket_messages (ticket_id, created_at);

create table public.ticket_events (
  id         bigint generated always as identity primary key,
  ticket_id  bigint not null references public.tickets(id) on delete cascade,
  actor_id   uuid references public.profiles(id),
  event_type text not null,
  note       text,
  created_at timestamptz not null default now()
);
create index on public.ticket_events (ticket_id, created_at);

create table public.escalations (
  id              bigint generated always as identity primary key,
  ticket_id       bigint not null references public.tickets(id) on delete cascade,
  level           int not null,
  escalated_to    uuid references public.profiles(id),
  reason          text not null,
  acknowledged_at timestamptz,
  acknowledged_by uuid references public.profiles(id),
  resolved_at     timestamptz,
  created_at      timestamptz not null default now()
);

create table public.kb_articles (
  id           bigint generated always as identity primary key,
  title        text not null,
  body         text not null,
  keywords     text not null default '',
  views        int not null default 0,
  helpful      int not null default 0,
  is_published boolean not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

create table public.canned_responses (
  id         bigint generated always as identity primary key,
  title      text not null,
  body       text not null,
  created_at timestamptz not null default now()
);

create table public.announcements (
  id         bigint generated always as identity primary key,
  title      text not null,
  body       text not null,
  ends_at    timestamptz,
  created_by uuid references public.profiles(id),
  created_at timestamptz not null default now()
);

create table public.blocked_emails (
  email      text primary key check (email = lower(email)),
  note       text,
  created_at timestamptz not null default now()
);

create table public.email_outbox (
  id         bigint generated always as identity primary key,
  to_email   text not null,
  subject    text not null,
  html       text not null,
  ticket_id  bigint references public.tickets(id) on delete set null,
  kind       text not null default 'info',
  status     text not null default 'pending' check (status in ('pending','sending','sent','failed')),
  attempts   int not null default 0,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  sent_at    timestamptz
);
create index on public.email_outbox (status, id);

-- Semua akses dari web lewat fungsi RPC di bawah. Tabel tidak bisa dibaca/ditulis langsung.
do $$
declare r record;
begin
  for r in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I enable row level security', r.tablename);
    execute format('revoke all on public.%I from anon, authenticated', r.tablename);
  end loop;
end $$;
revoke all on sequence public.ticket_seq from anon, authenticated;

-- ---------------------------------------------------------------------
--  Fungsi bantu (schema private)
-- ---------------------------------------------------------------------

-- Waktu sekarang. Saat pengujian bisa diganti dengan: set app.now = '2026-11-10 09:00+07'
create function private.app_now() returns timestamptz language sql stable as $$
  select coalesce(nullif(current_setting('app.now', true), '')::timestamptz, now())
$$;

create function private.setting(p_key text) returns text language sql stable security definer
set search_path = public, private as $$
  select value from public.settings where key = p_key
$$;

create function private.me() returns public.profiles language sql stable security definer
set search_path = public, private as $$
  select * from public.profiles
   where auth_user_id = auth.uid() and is_active and not is_blocked
$$;

create function private.require_me() returns public.profiles language plpgsql stable security definer
set search_path = public, private as $$
declare v public.profiles;
begin
  v := private.me();
  if v.id is null then
    raise exception 'Silakan login terlebih dahulu, atau akun Anda tidak aktif.' using errcode = '28000';
  end if;
  return v;
end $$;

create function private.is_staff(p public.profiles) returns boolean language sql immutable as $$
  select p.role in ('agent','supervisor','manager','admin')
$$;
create function private.is_lead(p public.profiles) returns boolean language sql immutable as $$
  select p.role in ('supervisor','manager','admin')
$$;

create function private.require_role(p public.profiles, variadic p_roles text[]) returns void language plpgsql immutable as $$
begin
  if not (p.role = any(p_roles)) then
    raise exception 'Anda tidak memiliki akses untuk tindakan ini.' using errcode = '42501';
  end if;
end $$;

-- ---- Jam kerja (zona waktu, jam & hari kerja dari tabel settings) ----
create function private.is_workday(d date) returns boolean language sql stable security definer
set search_path = public, private as $$
  select extract(dow from d)::int = any(string_to_array(private.setting('work_days'), ',')::int[])
     and not exists (select 1 from public.holidays where holiday_date = d)
$$;

-- Jumlah jam kerja di antara dua waktu
create function private.bh_between(a timestamptz, b timestamptz) returns numeric language plpgsql stable security definer
set search_path = public, private as $$
declare
  tz text := private.setting('timezone');
  ws int := private.setting('work_start')::int;
  we int := private.setting('work_end')::int;
  d date; d_end date; s timestamptz; e timestamptz; total numeric := 0;
begin
  if b is null or a is null or b <= a then return 0; end if;
  d := (a at time zone tz)::date;
  d_end := (b at time zone tz)::date;
  while d <= d_end loop
    if private.is_workday(d) then
      s := greatest(a, (d + make_time(ws, 0, 0)) at time zone tz);
      e := least(b, (d + make_time(we, 0, 0)) at time zone tz);
      if e > s then total := total + extract(epoch from e - s) / 3600; end if;
    end if;
    d := d + 1;
  end loop;
  return total;
end $$;

-- Tambah N jam kerja ke sebuah waktu
create function private.bh_add(a timestamptz, hours numeric) returns timestamptz language plpgsql stable security definer
set search_path = public, private as $$
declare
  tz text := private.setting('timezone');
  ws int := private.setting('work_start')::int;
  we int := private.setting('work_end')::int;
  d date := (a at time zone tz)::date;
  remaining numeric := hours * 3600;
  s timestamptz; e timestamptz; avail numeric;
begin
  for i in 1..4000 loop
    if private.is_workday(d) then
      s := greatest(a, (d + make_time(ws, 0, 0)) at time zone tz);
      e := (d + make_time(we, 0, 0)) at time zone tz;
      if e > s then
        avail := extract(epoch from e - s);
        if remaining <= avail then return s + make_interval(secs => remaining); end if;
        remaining := remaining - avail;
      end if;
    end if;
    d := d + 1;
  end loop;
  raise exception 'bh_add: tidak ada hari kerja dalam 10 tahun';
end $$;

create function private.elapsed(a timestamptz, b timestamptz, business boolean) returns numeric language sql stable as $$
  select case when business then private.bh_between(a, b)
              else greatest(0, extract(epoch from b - a) / 3600) end
$$;

create function private.add_hours(a timestamptz, hours numeric, business boolean) returns timestamptz language sql stable as $$
  select case when business then private.bh_add(a, hours) else a + make_interval(secs => hours * 3600) end
$$;

-- ---- Format & HTML ----
create function private.h(t text) returns text language sql immutable as $$
  select replace(replace(replace(replace(coalesce(t, ''), '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;')
$$;

create function private.fmt(ts timestamptz) returns text language sql stable security definer
set search_path = public, private as $$
  select case when ts is null then '-' else
    (array['Min','Sen','Sel','Rab','Kam','Jum','Sab'])[extract(dow from ts at time zone private.setting('timezone'))::int + 1] || ' ' ||
    extract(day from ts at time zone private.setting('timezone'))::int || ' ' ||
    (array['Jan','Feb','Mar','Apr','Mei','Jun','Jul','Agu','Sep','Okt','Nov','Des'])[extract(month from ts at time zone private.setting('timezone'))::int] || ' ' ||
    to_char(ts at time zone private.setting('timezone'), 'YYYY, HH24.MI') end
$$;

create function private.dur_text(hours numeric, business boolean) returns text language sql stable security definer
set search_path = public, private as $$
  select case
    when not business then trim_scale(hours)::text || ' jam'
    when mod(hours, (private.setting('work_end')::int - private.setting('work_start')::int)) = 0
      then trim_scale(hours / (private.setting('work_end')::int - private.setting('work_start')::int))::text || ' hari kerja'
    else trim_scale(hours)::text || ' jam kerja' end
$$;

create function private.norm_phone(p text) returns text language plpgsql immutable as $$
declare d text := regexp_replace(coalesce(p, ''), '\D', '', 'g');
begin
  if d = '' then return null; end if;
  if left(d, 1) = '0' then d := '62' || substr(d, 2); end if;
  if left(d, 1) = '8' then d := '62' || d; end if;
  return d;
end $$;

create function private.label_priority(p text) returns text language sql immutable as $$
  select case p when 'critical' then 'Kritis' when 'high' then 'Tinggi' when 'medium' then 'Sedang' else 'Rendah' end
$$;
create function private.label_status(s text) returns text language sql immutable as $$
  select case s when 'open' then 'Baru' when 'assigned' then 'Ditugaskan' when 'in_progress' then 'Sedang dikerjakan'
    when 'pending_user' then 'Menunggu respon pelapor' when 'resolved' then 'Selesai, menunggu konfirmasi'
    when 'closed' then 'Ditutup' else 'Dibatalkan' end
$$;

-- ---- Antrian email ----
create function private.mail(p_to_profile uuid, p_subject text, p_title text, p_body_html text,
                             p_ticket_id bigint, p_kind text, p_to_email text default null)
returns void language plpgsql security definer set search_path = public, private as $$
declare
  v_to text; v_name text; v_url text := rtrim(coalesce(private.setting('app_url'), ''), '/');
  v_app text := coalesce(private.setting('app_name'), 'Helpdesk');
  v_link text := '';
begin
  if p_to_profile is not null then
    select email, name into v_to, v_name from public.profiles where id = p_to_profile and is_active and not is_blocked;
  else
    v_to := lower(p_to_email);
  end if;
  if v_to is null or v_to = lower(coalesce(private.setting('helpdesk_email'), '')) then return; end if;
  if exists (select 1 from public.blocked_emails where email = v_to) then return; end if;
  if p_ticket_id is not null and v_url <> '' then
    v_link := '<p style="margin:24px 0 8px"><a href="' || v_url || '/#/tiket/' || p_ticket_id ||
      '" style="background:#1f5f99;color:#ffffff;padding:10px 18px;border-radius:6px;text-decoration:none;font-weight:600">Buka tiket</a></p>';
  end if;
  insert into public.email_outbox (to_email, subject, html, ticket_id, kind)
  values (v_to, p_subject,
    '<div style="font-family:Segoe UI,Arial,sans-serif;font-size:15px;line-height:1.5;color:#16212a;max-width:620px">' ||
    '<p style="font-size:12px;letter-spacing:1px;text-transform:uppercase;color:#5c6b78;margin:0 0 4px">' || private.h(v_app) || '</p>' ||
    '<h2 style="font-size:20px;margin:0 0 16px">' || private.h(p_title) || '</h2>' ||
    p_body_html || v_link ||
    '<hr style="border:none;border-top:1px solid #d7dfe6;margin:24px 0 8px">' ||
    '<p style="font-size:12px;color:#5c6b78;margin:0">' ||
    case when p_ticket_id is not null then 'Balas email ini untuk menanggapi tiket. Jangan ubah kode tiket pada subjek.'
         else 'Email otomatis dari ' || private.h(v_app) || '.' end || '</p></div>',
    p_ticket_id, p_kind);
end $$;

create function private.subject(t public.tickets) returns text language sql immutable as $$
  select '[' || t.code || '] ' || t.subject
$$;

create function private.quote_html(p_body text) returns text language sql immutable as $$
  select '<div style="border-left:3px solid #1f5f99;padding:4px 0 4px 12px;margin:12px 0;white-space:pre-wrap">' ||
         private.h(p_body) || '</div>'
$$;

create function private.ticket_facts(t public.tickets) returns text language sql stable security definer
set search_path = public, private as $$
  select '<table style="border-collapse:collapse;font-size:14px">' ||
    '<tr><td style="padding:2px 16px 2px 0;color:#5c6b78">Nomor</td><td><b>' || t.code || '</b></td></tr>' ||
    '<tr><td style="padding:2px 16px 2px 0;color:#5c6b78">Kategori</td><td>' || private.h(coalesce(c.name, '-')) || '</td></tr>' ||
    '<tr><td style="padding:2px 16px 2px 0;color:#5c6b78">Prioritas</td><td>' || private.label_priority(t.priority) || '</td></tr>' ||
    '<tr><td style="padding:2px 16px 2px 0;color:#5c6b78">Status</td><td>' || private.label_status(t.status) || '</td></tr>' ||
    '<tr><td style="padding:2px 16px 2px 0;color:#5c6b78">Petugas</td><td>' || private.h(coalesce(a.name, 'sedang dicarikan')) || '</td></tr>' ||
    '<tr><td style="padding:2px 16px 2px 0;color:#5c6b78">Target selesai</td><td>' || private.fmt(t.due_resolution_at) || '</td></tr></table>'
  from (select 1) x
  left join public.categories c on c.id = t.category_id
  left join public.profiles a on a.id = t.assignee_id
$$;

-- ---- Akses tiket ----
create function private.can_view(p public.profiles, t public.tickets) returns boolean language sql immutable as $$
  select p.id is not null and (
    p.role in ('admin','manager')
    or t.requester_id = p.id
    or (p.role in ('agent','supervisor') and (t.department_id = p.department_id or t.assignee_id = p.id)))
$$;

create function private.can_manage(p public.profiles, t public.tickets) returns boolean language sql immutable as $$
  select p.role in ('admin','manager')
      or (p.role in ('agent','supervisor') and (t.department_id = p.department_id or t.assignee_id = p.id))
$$;

create function private.get_ticket_row(p_id bigint) returns public.tickets language sql stable security definer
set search_path = public, private as $$
  select * from public.tickets where id = p_id
$$;

create function private.add_event(p_ticket bigint, p_actor uuid, p_type text, p_note text) returns void
language sql security definer set search_path = public, private as $$
  insert into public.ticket_events (ticket_id, actor_id, event_type, note, created_at)
  values (p_ticket, p_actor, p_type, p_note, private.app_now())
$$;

create function private.pick_assignee(p_department bigint) returns uuid language sql stable security definer
set search_path = public, private as $$
  select p.id from public.profiles p
    left join public.tickets t on t.assignee_id = p.id and t.status in ('open','assigned','in_progress','pending_user')
   where p.department_id = p_department and p.role = 'agent' and p.is_active and p.is_available and not p.is_blocked
   group by p.id
  having count(t.id) < max(p.max_open_tickets)
   order by count(t.id), min(p.created_at), min(p.name)
   limit 1
$$;

create function private.find_or_create_profile(p_email text, p_name text, p_phone text default null)
returns public.profiles language plpgsql security definer set search_path = public, private as $$
declare
  v public.profiles;
  e text := nullif(lower(trim(coalesce(p_email, ''))), '');
  ph text := private.norm_phone(p_phone);
begin
  if e is not null then select * into v from public.profiles where email = e; end if;
  if v.id is null and ph is not null then select * into v from public.profiles where phone = ph limit 1; end if;
  if v.id is null then
    insert into public.profiles (email, name, phone, role)
    values (e, coalesce(nullif(trim(p_name), ''), split_part(e, '@', 1), 'Pelapor'), ph, 'requester')
    returning * into v;
  elsif e is not null and v.email is null then
    update public.profiles set email = e where id = v.id returning * into v;
  end if;
  return v;
end $$;

-- Tiket lengkap sebagai JSON + nilai turunan untuk tampilan
create function private.ticket_view(t public.tickets) returns jsonb language sql stable security definer
set search_path = public, private as $$
  select to_jsonb(t) || jsonb_build_object(
    'requester_name', r.name, 'requester_email', r.email, 'requester_phone', r.phone,
    'requester_linked', r.auth_user_id is not null,
    'assignee_name', a.name, 'category_name', c.name, 'department_name', d.name,
    'waiting_hours', case when t.awaiting_since is not null and t.status in ('open','assigned','in_progress')
                          then round(private.elapsed(t.awaiting_since, private.app_now(), s.use_business_hours), 2) end,
    'sla_left_hours', case when t.status in ('open','assigned','in_progress','pending_user') and t.due_resolution_at is not null then
                        case when private.app_now() <= t.due_resolution_at
                             then round(private.elapsed(private.app_now(), t.due_resolution_at, s.use_business_hours), 2)
                             else -round(private.elapsed(t.due_resolution_at, private.app_now(), s.use_business_hours), 2) end end,
    'l1_hours', s.escalate_l1_hours, 'l2_hours', s.escalate_l2_hours, 'business', s.use_business_hours)
  from public.profiles r
  cross join public.sla_policies s
  left join public.profiles a on a.id = t.assignee_id
  left join public.categories c on c.id = t.category_id
  left join public.departments d on d.id = t.department_id
  where r.id = t.requester_id and s.priority = t.priority
$$;

-- ---------------------------------------------------------------------
--  Inti alur tiket (dipakai web dan email)
-- ---------------------------------------------------------------------
create function private.create_ticket_core(
  p_requester public.profiles, p_category_id bigint, p_subject text, p_description text, p_priority text,
  p_channel text, p_attachments jsonb, p_actor uuid, p_email_message_id text default null)
returns public.tickets language plpgsql security definer set search_path = public, private as $$
declare
  v_cat public.categories; v_sla public.sla_policies; t public.tickets;
  v_prio text; v_now timestamptz := private.app_now(); v_agent uuid; v_code text; v_sup uuid;
  v_desc text := trim(coalesce(p_description, ''));
begin
  if length(v_desc) < 5 then raise exception 'Mohon jelaskan masalah Anda (minimal 5 karakter).'; end if;
  if p_category_id is not null then
    select * into v_cat from public.categories where id = p_category_id and is_active;
    if v_cat.id is null then raise exception 'Kategori tidak ditemukan.'; end if;
  end if;
  v_prio := case when p_priority in ('low','medium','high','critical') then p_priority else coalesce(v_cat.default_priority, 'medium') end;
  select * into v_sla from public.sla_policies where priority = v_prio;
  v_agent := case when v_cat.id is not null then private.pick_assignee(v_cat.department_id) end;
  v_code := coalesce(private.setting('ticket_prefix'), 'TKT') || '-' ||
            to_char(v_now at time zone private.setting('timezone'), 'YYMM') || '-' ||
            lpad(nextval('public.ticket_seq')::text, 5, '0');

  insert into public.tickets (code, requester_id, category_id, department_id, assignee_id, subject, description, status,
                              priority, channel, awaiting_since, due_response_at, due_resolution_at, created_at, updated_at)
  values (v_code, p_requester.id, v_cat.id, v_cat.department_id, v_agent,
          left(regexp_replace(coalesce(nullif(trim(p_subject), ''), v_desc), '\s+', ' ', 'g'), 120), left(v_desc, 10000),
          case when v_agent is null then 'open' else 'assigned' end, v_prio, p_channel, v_now,
          private.add_hours(v_now, v_sla.response_hours, v_sla.use_business_hours),
          private.add_hours(v_now, v_sla.resolution_hours, v_sla.use_business_hours), v_now, v_now)
  returning * into t;

  insert into public.ticket_messages (ticket_id, author_id, author_type, body, attachments, source, email_message_id, created_at)
  values (t.id, p_requester.id, 'requester', left(v_desc, 10000), coalesce(p_attachments, '[]'),
          case when p_channel = 'email' then 'email' else 'web' end, p_email_message_id, v_now);

  perform private.add_event(t.id, coalesce(p_actor, p_requester.id), 'created',
    'Dibuat via ' || case p_channel when 'web' then 'web' when 'email' then 'email' when 'phone' then 'telepon' else 'datang langsung' end);
  if v_agent is not null then
    perform private.add_event(t.id, null, 'assigned',
      'Ditugaskan otomatis ke ' || (select name from public.profiles where id = v_agent) || ' (beban terendah)');
  end if;

  -- Email konfirmasi ke pelapor
  perform private.mail(p_requester.id, private.subject(t), 'Tiket Anda sudah kami terima',
    '<p>Halo ' || private.h(p_requester.name) || ', laporan Anda sudah tercatat.</p>' || private.ticket_facts(t) ||
    '<p>Target respon pertama: <b>' || private.fmt(t.due_response_at) || '</b></p>' || private.quote_html(v_desc),
    t.id, 'created');
  -- Email ke petugas / supervisor
  if v_agent is not null then
    perform private.mail(v_agent, private.subject(t), 'Tiket baru ditugaskan ke Anda',
      '<p>Dari <b>' || private.h(p_requester.name) || '</b>' || coalesce(' (' || private.h(p_requester.email) || ')', '') || '</p>' ||
      private.ticket_facts(t) || private.quote_html(v_desc), t.id, 'assigned');
  end if;
  if v_cat.id is not null and (v_agent is null or v_prio = 'critical') then
    select supervisor_id into v_sup from public.departments where id = v_cat.department_id;
    perform private.mail(v_sup, private.subject(t),
      case when v_agent is null then 'Tiket baru tanpa petugas (semua agen penuh / cuti)' else 'Tiket KRITIS baru di departemen Anda' end,
      private.ticket_facts(t) || private.quote_html(v_desc), t.id, 'unassigned');
  end if;
  if v_cat.id is null then   -- email tanpa kategori: kabari admin & supervisor departemen default
    perform private.mail(p.id, private.subject(t), 'Tiket baru dari email perlu dipilihkan kategori',
      private.ticket_facts(t) || private.quote_html(v_desc), t.id, 'uncategorized')
      from public.profiles p where p.role = 'admin' and p.is_active;
  end if;
  return t;
end $$;

create function private.requester_message(t public.tickets, p public.profiles, p_body text, p_attachments jsonb,
                                          p_source text, p_msgid text default null)
returns void language plpgsql security definer set search_path = public, private as $$
declare v_now timestamptz := private.app_now(); v_reopen boolean := t.status = 'resolved'; v_status text;
begin
  if t.status in ('closed','cancelled') then raise exception 'Tiket sudah ditutup. Silakan buat tiket baru.'; end if;
  if trim(coalesce(p_body, '')) = '' and coalesce(jsonb_array_length(p_attachments), 0) = 0 then
    raise exception 'Pesan tidak boleh kosong.';
  end if;
  insert into public.ticket_messages (ticket_id, author_id, author_type, body, attachments, source, email_message_id, created_at)
  values (t.id, p.id, 'requester', left(coalesce(p_body, ''), 10000), coalesce(p_attachments, '[]'), p_source, p_msgid, v_now);
  v_status := case when t.status in ('resolved','pending_user') then 'in_progress' else t.status end;
  update public.tickets set status = v_status, awaiting_since = coalesce(awaiting_since, v_now),
         resolved_at = case when v_reopen then null else resolved_at end,
         reopen_count = reopen_count + case when v_reopen then 1 else 0 end, updated_at = v_now
   where id = t.id;
  if v_reopen then perform private.add_event(t.id, p.id, 'reopened', 'Pelapor membalas setelah tiket diselesaikan');
  elsif v_status <> t.status then perform private.add_event(t.id, p.id, 'status', private.label_status(t.status) || ' → ' || private.label_status(v_status) || ' (pelapor membalas)');
  end if;
  perform private.mail(t.assignee_id, private.subject(t),
    case when v_reopen then 'Tiket dibuka kembali oleh pelapor' else 'Balasan baru dari pelapor' end,
    '<p><b>' || private.h(p.name) || '</b> menulis:</p>' || private.quote_html(coalesce(nullif(p_body, ''), '(lampiran)')),
    t.id, 'requester_reply');
end $$;

create function private.agent_message(t public.tickets, p public.profiles, p_body text, p_internal boolean,
                                      p_attachments jsonb, p_source text, p_msgid text default null)
returns void language plpgsql security definer set search_path = public, private as $$
declare v_now timestamptz := private.app_now();
begin
  if t.status in ('closed','cancelled') then raise exception 'Tiket sudah ditutup.'; end if;
  if trim(coalesce(p_body, '')) = '' then raise exception 'Pesan tidak boleh kosong.'; end if;
  insert into public.ticket_messages (ticket_id, author_id, author_type, body, is_internal, attachments, source, email_message_id, created_at)
  values (t.id, p.id, 'agent', left(p_body, 10000), coalesce(p_internal, false), coalesce(p_attachments, '[]'), p_source, p_msgid, v_now);
  if coalesce(p_internal, false) then
    update public.tickets set updated_at = v_now where id = t.id;
    return;
  end if;
  update public.tickets set first_response_at = coalesce(first_response_at, v_now), awaiting_since = null, escalation_level = 0,
         assignee_id = coalesce(assignee_id, p.id),
         status = case when status in ('open','assigned') then 'in_progress' else status end, updated_at = v_now
   where id = t.id;
  update public.escalations set resolved_at = v_now where ticket_id = t.id and resolved_at is null;
  if t.first_response_at is null then perform private.add_event(t.id, p.id, 'first_response', 'Respon pertama oleh ' || p.name); end if;
  if t.assignee_id is null then perform private.add_event(t.id, p.id, 'assigned', 'Diambil oleh ' || p.name); end if;
  perform private.mail(t.requester_id, private.subject(t), 'Balasan dari ' || p.name,
    private.quote_html(p_body) ||
    case when coalesce(jsonb_array_length(p_attachments), 0) > 0 then '<p>Ada lampiran pada tiket ini. Buka tiket untuk melihatnya.</p>' else '' end,
    t.id, 'agent_reply');
end $$;

create function private.change_ticket(p_ticket_id bigint, p_actor public.profiles, p_status text, p_priority text,
                                      p_assignee uuid, p_clear_assignee boolean, p_category_id bigint, p_note text)
returns public.tickets language plpgsql security definer set search_path = public, private as $$
declare
  t public.tickets; v_now timestamptz := private.app_now(); v_sla public.sla_policies; v_cat public.categories;
  v_new public.profiles; v_target uuid; v_status text := nullif(p_status, ''); v_prio text := nullif(p_priority, '');
  v_auto boolean := false;
begin
  select * into t from public.tickets where id = p_ticket_id for update;
  if t.id is null or not private.can_view(p_actor, t) then raise exception 'Tiket tidak ditemukan.'; end if;
  if not private.can_manage(p_actor, t) then raise exception 'Anda tidak memiliki akses untuk mengubah tiket ini.'; end if;
  if v_status is not null and v_status not in ('open','assigned','in_progress','pending_user','resolved','closed','cancelled') then
    raise exception 'Status tidak valid.'; end if;
  if v_prio is not null and v_prio not in ('low','medium','high','critical') then raise exception 'Prioritas tidak valid.'; end if;

  -- Kategori (memindahkan ke departemen lain)
  if p_category_id is not null and p_category_id is distinct from t.category_id then
    select * into v_cat from public.categories where id = p_category_id and is_active;
    if v_cat.id is null then raise exception 'Kategori tidak ditemukan.'; end if;
    update public.tickets set category_id = v_cat.id, department_id = v_cat.department_id, updated_at = v_now where id = t.id;
    perform private.add_event(t.id, p_actor.id, 'category', 'Kategori diubah ke ' || v_cat.name);
    if t.assignee_id is null or (select department_id from public.profiles where id = t.assignee_id) is distinct from v_cat.department_id then
      if p_assignee is null and not coalesce(p_clear_assignee, false) then
        p_assignee := private.pick_assignee(v_cat.department_id);
        v_auto := true;
        if p_assignee is null then p_clear_assignee := true; end if;
      end if;
    end if;
    select * into t from public.tickets where id = t.id;
  end if;

  if v_prio is not null and v_prio <> t.priority then
    select * into v_sla from public.sla_policies where priority = v_prio;
    update public.tickets set priority = v_prio, sla_warning_sent = false, updated_at = v_now,
           due_response_at = private.add_hours(created_at, v_sla.response_hours, v_sla.use_business_hours),
           due_resolution_at = private.add_hours(created_at, v_sla.resolution_hours, v_sla.use_business_hours)
     where id = t.id;
    perform private.add_event(t.id, p_actor.id, 'priority', 'Prioritas ' || private.label_priority(t.priority) || ' → ' || private.label_priority(v_prio));
  end if;

  -- Petugas
  if v_status = 'assigned' and t.assignee_id is null and p_assignee is null then p_assignee := p_actor.id; end if;
  if p_assignee is not null or coalesce(p_clear_assignee, false) then
    v_target := case when coalesce(p_clear_assignee, false) and p_assignee is null then null else p_assignee end;
    if v_target is distinct from t.assignee_id then
      if v_target is not null and v_target <> p_actor.id and not private.is_lead(p_actor) and not v_auto then
        raise exception 'Hanya atasan yang dapat mengalihkan tiket ke petugas lain.';
      end if;
      if v_target is not null then
        select * into v_new from public.profiles where id = v_target and role <> 'requester' and is_active;
        if v_new.id is null then raise exception 'Petugas tidak valid.'; end if;
      end if;
      update public.tickets set assignee_id = v_target,
             status = case when status = 'open' and v_target is not null then 'assigned' else status end, updated_at = v_now
       where id = t.id;
      perform private.add_event(t.id, p_actor.id, 'assigned',
        case when v_target is null then 'Petugas dikosongkan' when v_target = p_actor.id then 'Diambil oleh ' || p_actor.name
             else 'Ditugaskan ke ' || v_new.name end);
      if v_target is not null and v_target <> p_actor.id then
        select * into t from public.tickets where id = t.id;
        perform private.mail(v_target, private.subject(t), 'Tiket dialihkan ke Anda oleh ' || p_actor.name,
          private.ticket_facts(t) || private.quote_html(t.description), t.id, 'reassigned');
      end if;
    end if;
    select * into t from public.tickets where id = t.id;
  end if;

  -- Status
  if v_status is not null and v_status <> t.status then
    update public.tickets set status = v_status, updated_at = v_now,
           resolved_at = case when v_status = 'resolved' then v_now when v_status in ('open','assigned','in_progress') then null else resolved_at end,
           closed_at = case when v_status in ('closed','cancelled') then v_now else closed_at end,
           awaiting_since = case when v_status in ('pending_user','resolved','closed','cancelled') then null else awaiting_since end,
           escalation_level = case when v_status in ('pending_user','resolved','closed','cancelled') then 0 else escalation_level end
     where id = t.id;
    if v_status in ('pending_user','resolved','closed','cancelled') then
      update public.escalations set resolved_at = v_now where ticket_id = t.id and resolved_at is null;
    end if;
    perform private.add_event(t.id, p_actor.id, 'status',
      private.label_status(t.status) || ' → ' || private.label_status(v_status) || coalesce(': ' || nullif(trim(p_note), ''), ''));
    if nullif(trim(p_note), '') is not null then
      insert into public.ticket_messages (ticket_id, author_id, author_type, body, created_at) values (t.id, p_actor.id, 'agent', trim(p_note), v_now);
      if t.first_response_at is null then
        update public.tickets set first_response_at = v_now where id = t.id;
      end if;
    end if;
    if v_status = 'resolved' then
      perform private.mail(t.requester_id, private.subject(t), 'Tiket Anda telah diselesaikan',
        coalesce('<p>Catatan petugas:</p>' || private.quote_html(nullif(trim(p_note), '')), '') ||
        '<p>Apakah masalah Anda sudah teratasi?</p><ul><li>Bila <b>sudah</b>: buka tiket lalu tekan <b>Sudah selesai</b>, ' ||
        'atau balas email ini dengan kata <b>SELESAI</b>.</li><li>Bila <b>belum</b>: balas email ini dan jelaskan kendala yang masih ada.</li></ul>' ||
        '<p>Tanpa jawaban dalam ' || private.setting('auto_close_hours') || ' jam, tiket ditutup otomatis.</p>',
        t.id, 'resolved');
    elsif v_status in ('pending_user','closed','cancelled','in_progress') then
      perform private.mail(t.requester_id, private.subject(t), 'Status tiket: ' || private.label_status(v_status),
        coalesce(private.quote_html(nullif(trim(p_note), '')), '') ||
        case when v_status = 'pending_user' then '<p>Petugas menunggu informasi dari Anda. Balas email ini untuk menanggapi.</p>' else '' end,
        t.id, 'status');
    end if;
  end if;
  select * into t from public.tickets where id = t.id;
  return t;
end $$;

-- ---------------------------------------------------------------------
--  RPC untuk aplikasi web (dipanggil dengan supabase.rpc)
-- ---------------------------------------------------------------------

-- Data awal setelah login: profil, pengaturan, master data
create function public.app_bootstrap() returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  update public.profiles set last_seen_at = now() where id = v.id;
  return jsonb_build_object(
    'me', to_jsonb(v) || jsonb_build_object('department_name', (select name from public.departments where id = v.department_id)),
    'now', private.app_now(),
    'settings', (select jsonb_object_agg(key, value) from public.settings
                  where key in ('app_name','app_url','timezone','work_start','work_end','work_days','auto_close_hours','helpdesk_email','ticket_prefix')),
    'departments', coalesce((select jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name, 'supervisor_id', d.supervisor_id, 'manager_id', d.manager_id,
                                     'supervisor_name', s.name, 'manager_name', m.name) order by d.name)
                               from public.departments d left join public.profiles s on s.id = d.supervisor_id left join public.profiles m on m.id = d.manager_id), '[]'),
    'categories', coalesce((select jsonb_agg(to_jsonb(c) || jsonb_build_object('department_name', d.name) order by c.sort_order, c.name)
                              from public.categories c join public.departments d on d.id = c.department_id
                             where c.is_active or private.is_staff(v)), '[]'),
    'staff', case when private.is_staff(v) then coalesce((select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'role', role,
                     'department_id', department_id, 'is_available', is_available) order by name)
                     from public.profiles where role <> 'requester' and is_active), '[]') else '[]' end,
    'sla', (select jsonb_agg(to_jsonb(s) order by array_position(array['critical','high','medium','low'], s.priority)) from public.sla_policies s),
    'canned', case when private.is_staff(v) then coalesce((select jsonb_agg(to_jsonb(c) order by title) from public.canned_responses c), '[]') else '[]' end,
    'announcements', coalesce((select jsonb_agg(to_jsonb(a) order by created_at desc) from public.announcements a
                                where a.ends_at is null or a.ends_at > private.app_now()), '[]'),
    'holidays', coalesce((select jsonb_agg(to_jsonb(x) order by holiday_date) from public.holidays x), '[]'));
end $$;

create function public.update_my_profile(p_name text, p_phone text default null) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  if length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Nama minimal 2 karakter.'; end if;
  update public.profiles set name = trim(p_name), phone = private.norm_phone(p_phone) where id = v.id returning * into v;
  return to_jsonb(v);
end $$;

create function public.set_my_availability(p_available boolean) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  if not private.is_staff(v) then raise exception 'Hanya untuk petugas.'; end if;
  update public.profiles set is_available = p_available where id = v.id returning * into v;
  return to_jsonb(v);
end $$;

create function public.create_ticket(p_category_id bigint, p_description text, p_subject text default null,
  p_priority text default null, p_attachments jsonb default '[]', p_requester_email text default null,
  p_requester_name text default null, p_requester_phone text default null, p_channel text default 'web')
returns jsonb language plpgsql security definer set search_path = public, private as $$
declare
  v public.profiles := private.require_me(); v_req public.profiles := v; t public.tickets; a jsonb;
begin
  -- Lampiran hanya boleh dari folder unggahan milik sendiri
  for a in select * from jsonb_array_elements(coalesce(p_attachments, '[]')) loop
    if a->>'path' is null or a->>'path' not like 'u/' || auth.uid()::text || '/%' then raise exception 'Lampiran tidak valid.'; end if;
  end loop;
  if jsonb_array_length(coalesce(p_attachments, '[]')) > 5 then raise exception 'Maksimal 5 lampiran.'; end if;

  if coalesce(p_requester_email, p_requester_phone, p_requester_name) is not null then
    if not private.is_staff(v) then raise exception 'Hanya petugas yang dapat membuat tiket atas nama orang lain.'; end if;
    if nullif(trim(coalesce(p_requester_name, '')), '') is null then raise exception 'Nama pelapor wajib diisi.'; end if;
    v_req := private.find_or_create_profile(p_requester_email, p_requester_name, p_requester_phone);
  elsif not private.is_staff(v) and
        (select count(*) from public.tickets where requester_id = v.id and created_at > private.app_now() - interval '1 hour') >= 10 then
    raise exception 'Terlalu banyak tiket dalam 1 jam. Silakan tunggu sebentar.';
  end if;

  t := private.create_ticket_core(v_req, p_category_id, p_subject, p_description,
         case when private.is_staff(v) then p_priority end,
         case when private.is_staff(v) and p_channel in ('web','email','phone','walkin') then p_channel else 'web' end,
         p_attachments, v.id);
  return private.ticket_view(t);
end $$;

create function public.reply_ticket(p_ticket_id bigint, p_body text, p_internal boolean default false,
                                    p_attachments jsonb default '[]')
returns jsonb language plpgsql security definer set search_path = public, private as $$
declare v public.profiles := private.require_me(); t public.tickets; a jsonb;
begin
  select * into t from public.tickets where id = p_ticket_id for update;
  if t.id is null or not private.can_view(v, t) then raise exception 'Tiket tidak ditemukan.'; end if;
  for a in select * from jsonb_array_elements(coalesce(p_attachments, '[]')) loop
    if a->>'path' is null or a->>'path' not like 'u/' || auth.uid()::text || '/%' then raise exception 'Lampiran tidak valid.'; end if;
  end loop;
  if t.requester_id = v.id or not private.can_manage(v, t) then
    perform private.requester_message(t, v, p_body, p_attachments, 'web');
  else
    perform private.agent_message(t, v, p_body, p_internal, p_attachments, 'web');
  end if;
  return public.get_ticket(p_ticket_id);
end $$;

create function public.update_ticket(p_ticket_id bigint, p_status text default null, p_priority text default null,
  p_assignee_id uuid default null, p_clear_assignee boolean default false, p_category_id bigint default null, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  if not private.is_staff(v) then raise exception 'Hanya petugas yang dapat mengubah tiket.'; end if;
  perform private.change_ticket(p_ticket_id, v, p_status, p_priority, p_assignee_id, p_clear_assignee, p_category_id, p_note);
  return public.get_ticket(p_ticket_id);
end $$;

create function public.confirm_resolution(p_ticket_id bigint, p_solved boolean) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me(); t public.tickets; v_now timestamptz := private.app_now();
begin
  select * into t from public.tickets where id = p_ticket_id for update;
  if t.id is null or t.requester_id <> v.id then raise exception 'Tiket tidak ditemukan.'; end if;
  if t.status <> 'resolved' then return public.get_ticket(p_ticket_id); end if;
  if p_solved then
    update public.tickets set status = 'closed', closed_at = v_now, updated_at = v_now where id = t.id;
    perform private.add_event(t.id, v.id, 'status', 'Dikonfirmasi selesai oleh pelapor');
  else
    update public.tickets set status = 'in_progress', resolved_at = null, reopen_count = reopen_count + 1,
           awaiting_since = v_now, updated_at = v_now where id = t.id;
    perform private.add_event(t.id, v.id, 'reopened', 'Pelapor menyatakan belum selesai');
    perform private.mail(t.assignee_id, private.subject(t), 'Pelapor menyatakan tiket BELUM selesai',
      private.ticket_facts(t), t.id, 'reopened');
  end if;
  return public.get_ticket(p_ticket_id);
end $$;

create function public.rate_ticket(p_ticket_id bigint, p_score int, p_comment text default null) returns jsonb
language plpgsql security definer set search_path = public, private as $$
declare v public.profiles := private.require_me(); t public.tickets;
begin
  select * into t from public.tickets where id = p_ticket_id;
  if t.id is null or t.requester_id <> v.id then raise exception 'Tiket tidak ditemukan.'; end if;
  if t.status not in ('resolved','closed') then raise exception 'Penilaian diberikan setelah tiket selesai.'; end if;
  if p_score not between 1 and 5 then raise exception 'Nilai harus 1–5.'; end if;
  update public.tickets set csat_score = p_score, csat_comment = nullif(trim(coalesce(p_comment, '')), ''), updated_at = private.app_now() where id = t.id;
  perform private.add_event(t.id, v.id, 'csat', 'Penilaian ' || p_score || '/5' || coalesce(': ' || nullif(trim(p_comment), ''), ''));
  return public.get_ticket(p_ticket_id);
end $$;

create function public.cancel_ticket(p_ticket_id bigint) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me(); t public.tickets; v_now timestamptz := private.app_now();
begin
  select * into t from public.tickets where id = p_ticket_id for update;
  if t.id is null or t.requester_id <> v.id then raise exception 'Tiket tidak ditemukan.'; end if;
  if t.status not in ('open','assigned','in_progress','pending_user') then raise exception 'Tiket ini tidak dapat dibatalkan.'; end if;
  update public.tickets set status = 'cancelled', closed_at = v_now, awaiting_since = null, escalation_level = 0, updated_at = v_now where id = t.id;
  update public.escalations set resolved_at = v_now where ticket_id = t.id and resolved_at is null;
  perform private.add_event(t.id, v.id, 'status', 'Dibatalkan oleh pelapor');
  perform private.mail(t.assignee_id, private.subject(t), 'Tiket dibatalkan oleh pelapor', private.ticket_facts(t), t.id, 'cancelled');
  return public.get_ticket(p_ticket_id);
end $$;

create function public.get_ticket(p_id bigint) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me(); t public.tickets; v_staff boolean;
begin
  select * into t from public.tickets where id = p_id;
  if t.id is null or not private.can_view(v, t) then raise exception 'Tiket tidak ditemukan.'; end if;
  v_staff := private.can_manage(v, t) and t.requester_id <> v.id;
  return private.ticket_view(t) || jsonb_build_object(
    'can_manage', private.can_manage(v, t),
    'is_requester', t.requester_id = v.id,
    'messages', coalesce((select jsonb_agg(to_jsonb(m) || jsonb_build_object('author_name', u.name) order by m.created_at, m.id)
                            from public.ticket_messages m left join public.profiles u on u.id = m.author_id
                           where m.ticket_id = t.id and (v_staff or not m.is_internal)), '[]'),
    'events', case when private.is_staff(v) then coalesce((select jsonb_agg(to_jsonb(e) || jsonb_build_object('actor_name', u.name) order by e.created_at, e.id)
                            from public.ticket_events e left join public.profiles u on u.id = e.actor_id where e.ticket_id = t.id), '[]') else '[]' end,
    'escalations', case when private.is_staff(v) then coalesce((select jsonb_agg(to_jsonb(x) || jsonb_build_object('escalated_to_name', u.name) order by x.created_at)
                            from public.escalations x left join public.profiles u on u.id = x.escalated_to where x.ticket_id = t.id), '[]') else '[]' end);
end $$;

create function public.list_tickets(p_filter text default 'active', p_q text default null, p_priority text default null,
                                    p_department_id bigint default null, p_limit int default 200)
returns jsonb language plpgsql security definer set search_path = public, private as $$
declare v public.profiles := private.require_me(); v_now timestamptz := private.app_now(); v_q text := nullif(trim(coalesce(p_q, '')), '');
begin
  return coalesce((
    select jsonb_agg(private.ticket_view(s.tk) order by
             (s.tk).escalation_level desc,
             case when (s.tk).status in ('open','assigned','in_progress','pending_user') then 0 else 1 end,
             array_position(array['critical','high','medium','low'], (s.tk).priority),
             (s.tk).created_at desc)
      from (select t as tk from public.tickets t
             where private.can_view(v, t)
               and (v.role <> 'requester' or t.requester_id = v.id)
               and case coalesce(p_filter, 'active')
                     when 'active'     then t.status in ('open','assigned','in_progress','pending_user')
                     when 'mine'       then t.assignee_id = v.id and t.status in ('open','assigned','in_progress','pending_user','resolved')
                     when 'requested'  then t.requester_id = v.id
                     when 'unassigned' then t.assignee_id is null and t.status = 'open'
                     when 'escalated'  then t.escalation_level > 0 and t.status in ('open','assigned','in_progress')
                     when 'overdue'    then t.status in ('open','assigned','in_progress') and t.due_resolution_at < v_now
                     when 'done'       then t.status in ('resolved','closed','cancelled')
                     when 'kanban'     then t.status in ('open','assigned','in_progress','pending_user','resolved')
                                         or (t.status = 'closed' and t.closed_at > v_now - interval '7 days')
                     else true end
               and (p_priority is null or p_priority = '' or t.priority = p_priority)
               and (p_department_id is null or t.department_id = p_department_id)
               and (v_q is null or t.code ilike '%' || v_q || '%' or t.subject ilike '%' || v_q || '%'
                    or exists (select 1 from public.profiles r where r.id = t.requester_id and (r.name ilike '%' || v_q || '%' or r.email ilike '%' || v_q || '%')))
             order by t.created_at desc
             limit least(coalesce(p_limit, 200), 1000)) s), '[]');
end $$;

create function public.list_escalations() returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  if not private.is_lead(v) then raise exception 'Hanya untuk atasan.'; end if;
  return coalesce((select jsonb_agg(to_jsonb(x) || jsonb_build_object('code', t.code, 'subject', t.subject, 'priority', t.priority,
                                     'status', t.status, 'assignee_name', a.name, 'escalated_to_name', u.name, 'department_name', d.name)
                                     order by x.level desc, x.created_at)
                     from public.escalations x join public.tickets t on t.id = x.ticket_id
                     left join public.profiles a on a.id = t.assignee_id left join public.profiles u on u.id = x.escalated_to
                     left join public.departments d on d.id = t.department_id
                    where x.resolved_at is null and private.can_view(v, t)), '[]');
end $$;

create function public.ack_escalation(p_escalation_id bigint) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me(); e public.escalations; t public.tickets;
begin
  if not private.is_lead(v) then raise exception 'Hanya untuk atasan.'; end if;
  select * into e from public.escalations where id = p_escalation_id;
  select * into t from public.tickets where id = e.ticket_id;
  if e.id is null or not private.can_view(v, t) then raise exception 'Eskalasi tidak ditemukan.'; end if;
  if e.acknowledged_at is null then
    update public.escalations set acknowledged_at = private.app_now(), acknowledged_by = v.id where id = e.id;
    perform private.add_event(e.ticket_id, v.id, 'escalation_ack', 'Eskalasi L' || e.level || ' ditanggapi oleh ' || v.name);
  end if;
  return public.get_ticket(e.ticket_id);
end $$;

-- ---- Panduan / FAQ ----
create function public.list_kb(p_q text default null) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me(); v_q text := nullif(trim(coalesce(p_q, '')), '');
begin
  return coalesce((select jsonb_agg(to_jsonb(k) order by k.helpful desc, k.views desc) from public.kb_articles k
                    where (k.is_published or private.is_lead(v))
                      and (v_q is null or k.title ilike '%' || v_q || '%' or k.body ilike '%' || v_q || '%' or k.keywords ilike '%' || v_q || '%')), '[]');
end $$;

-- Saran panduan untuk teks masalah yang sedang ditulis pelapor
create function public.suggest_kb(p_text text) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me(); v_words text[];
begin
  v_words := array(select distinct w from regexp_split_to_table(lower(regexp_replace(coalesce(p_text, ''), '[^a-zA-Z0-9\s]', ' ', 'g')), '\s+') w
                    where length(w) >= 4);
  if cardinality(v_words) = 0 then return '[]'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'title', title, 'body', body) order by score desc)
    from (select s.* from (select k.*,
            (select count(*) from unnest(string_to_array(lower(replace(k.keywords, ' ', '')), ',')) kw where kw = any(v_words))
            + 0.5 * (select count(*) from regexp_split_to_table(lower(k.title), '\s+') tw where length(tw) >= 4 and tw = any(v_words)) as score
            from public.kb_articles k where k.is_published) s
    where s.score >= 1 order by s.score desc limit 3) top), '[]');
end $$;

create function public.kb_feedback(p_id bigint, p_helpful boolean) returns void language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  update public.kb_articles set views = views + 1, helpful = helpful + case when p_helpful then 1 else 0 end where id = p_id;
end $$;

-- ---- Dashboard ----
create function public.dashboard() returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare
  v public.profiles := private.require_me(); v_now timestamptz := private.app_now(); d30 timestamptz := v_now - interval '30 days';
  tz text := private.setting('timezone');
begin
  if not private.is_staff(v) then raise exception 'Hanya untuk petugas.'; end if;
  return (
  with vis as (select * from public.tickets t where private.can_view(v, t))
  select jsonb_build_object(
    'kpi', (select jsonb_build_object(
        'active', count(*) filter (where status in ('open','assigned','in_progress','pending_user')),
        'unassigned', count(*) filter (where status = 'open' and assignee_id is null),
        'overdue', count(*) filter (where status in ('open','assigned','in_progress') and due_resolution_at < v_now),
        'escalated', count(*) filter (where status in ('open','assigned','in_progress') and escalation_level > 0),
        'escalated_l2', count(*) filter (where status in ('open','assigned','in_progress') and escalation_level = 2),
        'avg_first_response_hours', round(avg(extract(epoch from first_response_at - created_at) / 3600) filter (where created_at >= d30 and first_response_at is not null), 2),
        'avg_resolution_hours', round(avg(extract(epoch from resolved_at - created_at) / 3600) filter (where resolved_at >= d30), 2),
        'sla_pct', round(100.0 * count(*) filter (where resolved_at >= d30 and resolved_at <= due_resolution_at)
                         / nullif(count(*) filter (where resolved_at >= d30), 0), 1),
        'resolved_30d', count(*) filter (where resolved_at >= d30),
        'csat', round(avg(csat_score) filter (where closed_at >= d30), 2),
        'csat_n', count(*) filter (where closed_at >= d30 and csat_score is not null)) from vis),
    'status', (select coalesce(jsonb_object_agg(status, n), '{}') from (select status, count(*) n from vis group by status) s),
    'trend', (select jsonb_agg(jsonb_build_object('day', to_char(day, 'YYYY-MM-DD'),
                 'created', (select count(*) from vis where (created_at at time zone tz)::date = day),
                 'resolved', (select count(*) from vis where (resolved_at at time zone tz)::date = day)) order by day)
                from generate_series((v_now at time zone tz)::date - 13, (v_now at time zone tz)::date, interval '1 day') g(day)),
    'departments', case when private.is_lead(v) then (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name,
         'active', (select count(*) from vis where department_id = d.id and status in ('open','assigned','in_progress','pending_user')),
         'overdue', (select count(*) from vis where department_id = d.id and status in ('open','assigned','in_progress') and due_resolution_at < v_now),
         'escalated', (select count(*) from vis where department_id = d.id and status in ('open','assigned','in_progress') and escalation_level > 0),
         'csat', (select round(avg(csat_score), 2) from vis where department_id = d.id)) order by d.name), '[]')
       from public.departments d where v.role <> 'supervisor' or d.id = v.department_id) else '[]' end,
    'agents', (select coalesce(jsonb_agg(x order by (x->>'active')::int desc, x->>'name'), '[]') from (
        select jsonb_build_object('id', p.id, 'name', p.name, 'is_available', p.is_available, 'department', d.name,
          'active', (select count(*) from public.tickets t where t.assignee_id = p.id and t.status in ('open','assigned','in_progress','pending_user')),
          'resolved_30d', (select count(*) from public.tickets t where t.assignee_id = p.id and t.resolved_at >= d30),
          'escalated', (select count(*) from public.tickets t where t.assignee_id = p.id and t.status in ('open','assigned','in_progress') and t.escalation_level > 0),
          'avg_first_response_hours', (select round(avg(extract(epoch from t.first_response_at - t.created_at) / 3600), 2) from public.tickets t
                                        where t.assignee_id = p.id and t.created_at >= d30 and t.first_response_at is not null),
          'csat', (select round(avg(t.csat_score), 2) from public.tickets t where t.assignee_id = p.id and t.closed_at >= d30)) x
        from public.profiles p left join public.departments d on d.id = p.department_id
        where p.role in ('agent','supervisor') and p.is_active
          and case v.role when 'agent' then p.id = v.id when 'supervisor' then p.department_id = v.department_id else true end) a),
    'attention', (select coalesce(jsonb_agg(private.ticket_view(s.tk) order by (s.tk).escalation_level desc, (s.tk).due_resolution_at), '[]') from (
        select t as tk from public.tickets t where private.can_view(v, t) and status in ('open','assigned','in_progress')
           and (escalation_level > 0 or due_resolution_at < v_now or assignee_id is null)
         order by escalation_level desc, due_resolution_at limit 8) s),
    'categories', (select coalesce(jsonb_agg(jsonb_build_object('name', name, 'n', n) order by n desc), '[]') from (
        select c.name, count(*) n from vis t join public.categories c on c.id = t.category_id
         where t.created_at >= d30 group by c.name order by n desc limit 8) c)));
end $$;

create function public.export_tickets(p_days int default 90) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  if not private.is_lead(v) then raise exception 'Hanya untuk atasan.'; end if;
  return coalesce((select jsonb_agg(private.ticket_view(t) order by t.created_at) from public.tickets t
                    where private.can_view(v, t) and t.created_at >= private.app_now() - make_interval(days => least(greatest(p_days, 1), 366))), '[]');
end $$;

-- ---- Pengguna ----
create function public.admin_list_users(p_q text default null, p_role text default null) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me(); v_q text := nullif(trim(coalesce(p_q, '')), '');
begin
  if not private.is_lead(v) then raise exception 'Hanya untuk atasan.'; end if;
  return coalesce((select jsonb_agg(to_jsonb(p) || jsonb_build_object('department_name', d.name, 'linked', p.auth_user_id is not null,
                     'tickets', (select count(*) from public.tickets t where t.requester_id = p.id))
                   order by case when p.role = 'requester' then 1 else 0 end, p.name)
     from (select * from public.profiles p
            where (p_role is null or p_role = '' or p.role = p_role)
              and (v_q is null or p.name ilike '%' || v_q || '%' or p.email ilike '%' || v_q || '%' or p.phone ilike '%' || v_q || '%')
            order by case when p.role = 'requester' then 1 else 0 end, p.name limit 1000) p
     left join public.departments d on d.id = p.department_id), '[]');
end $$;

create function public.admin_save_user(p_id uuid, p_email text, p_name text, p_phone text default null, p_role text default 'requester',
  p_department_id bigint default null, p_is_active boolean default true, p_is_available boolean default true,
  p_is_blocked boolean default false, p_max_open_tickets int default 25)
returns jsonb language plpgsql security definer set search_path = public, private as $$
declare v public.profiles := private.require_me(); r public.profiles; e text := nullif(lower(trim(coalesce(p_email, ''))), '');
begin
  if not private.is_lead(v) then raise exception 'Hanya untuk atasan.'; end if;
  if v.role <> 'admin' then
    -- Supervisor/manager hanya boleh mengatur ketersediaan & blokir pelapor
    update public.profiles set is_available = coalesce(p_is_available, is_available),
           is_blocked = case when role = 'requester' then coalesce(p_is_blocked, is_blocked) else is_blocked end
     where id = p_id returning * into r;
    if r.id is null then raise exception 'Pengguna tidak ditemukan.'; end if;
    return to_jsonb(r);
  end if;
  if p_role not in ('requester','agent','supervisor','manager','admin') then raise exception 'Peran tidak valid.'; end if;
  if length(trim(coalesce(p_name, ''))) < 2 then raise exception 'Nama wajib diisi.'; end if;
  if p_role <> 'requester' and e is null then raise exception 'Staf wajib memiliki email (dipakai untuk login dan notifikasi).'; end if;
  if p_id = v.id and p_role <> 'admin' and (select count(*) from public.profiles where role = 'admin' and is_active) <= 1 then
    raise exception 'Tidak bisa melepas peran admin terakhir.';
  end if;
  begin
    if p_id is null then
      insert into public.profiles (email, name, phone, role, department_id, is_active, is_available, is_blocked, max_open_tickets)
      values (e, trim(p_name), private.norm_phone(p_phone), p_role, p_department_id, p_is_active, p_is_available, p_is_blocked, coalesce(p_max_open_tickets, 25))
      returning * into r;
    else
      update public.profiles set email = e, name = trim(p_name), phone = private.norm_phone(p_phone), role = p_role,
             department_id = p_department_id, is_active = p_is_active, is_available = p_is_available, is_blocked = p_is_blocked,
             max_open_tickets = coalesce(p_max_open_tickets, max_open_tickets)
       where id = p_id returning * into r;
      if r.id is null then raise exception 'Pengguna tidak ditemukan.'; end if;
    end if;
  exception when unique_violation then
    raise exception 'Email tersebut sudah dipakai pengguna lain.';
  end;
  return to_jsonb(r);
end $$;

-- ---- Master data (admin) ----
create function public.admin_save_department(p_id bigint, p_name text, p_supervisor_id uuid default null, p_manager_id uuid default null)
returns jsonb language plpgsql security definer set search_path = public, private as $$
declare v public.profiles := private.require_me(); r public.departments;
begin
  perform private.require_role(v, 'admin');
  if p_id is null then
    insert into public.departments (name, supervisor_id, manager_id) values (trim(p_name), p_supervisor_id, p_manager_id) returning * into r;
  else
    update public.departments set name = coalesce(nullif(trim(p_name), ''), name), supervisor_id = p_supervisor_id, manager_id = p_manager_id
     where id = p_id returning * into r;
  end if;
  return to_jsonb(r);
exception when unique_violation then raise exception 'Nama departemen sudah ada.';
end $$;

create function public.admin_save_category(p_id bigint, p_name text, p_department_id bigint, p_default_priority text default 'medium',
  p_sort_order int default 99, p_is_active boolean default true)
returns jsonb language plpgsql security definer set search_path = public, private as $$
declare v public.profiles := private.require_me(); r public.categories;
begin
  perform private.require_role(v, 'admin');
  if p_id is null then
    insert into public.categories (name, department_id, default_priority, sort_order, is_active)
    values (trim(p_name), p_department_id, p_default_priority, coalesce(p_sort_order, 99), coalesce(p_is_active, true)) returning * into r;
  else
    update public.categories set name = coalesce(nullif(trim(p_name), ''), name), department_id = coalesce(p_department_id, department_id),
           default_priority = coalesce(p_default_priority, default_priority), sort_order = coalesce(p_sort_order, sort_order),
           is_active = coalesce(p_is_active, is_active) where id = p_id returning * into r;
  end if;
  return to_jsonb(r);
end $$;

create function public.admin_save_sla(p_priority text, p_response_hours numeric, p_resolution_hours numeric,
  p_escalate_l1_hours numeric, p_escalate_l2_hours numeric, p_use_business_hours boolean)
returns jsonb language plpgsql security definer set search_path = public, private as $$
declare v public.profiles := private.require_me(); r public.sla_policies;
begin
  perform private.require_role(v, 'admin');
  if p_escalate_l2_hours <= p_escalate_l1_hours then raise exception 'Batas eskalasi L2 harus lebih besar dari L1.'; end if;
  if least(p_response_hours, p_resolution_hours, p_escalate_l1_hours) <= 0 then raise exception 'Semua nilai jam harus lebih dari 0.'; end if;
  update public.sla_policies set response_hours = p_response_hours, resolution_hours = p_resolution_hours,
         escalate_l1_hours = p_escalate_l1_hours, escalate_l2_hours = p_escalate_l2_hours, use_business_hours = p_use_business_hours
   where priority = p_priority returning * into r;
  return to_jsonb(r);
end $$;

create function public.admin_save_settings(p_values jsonb) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me(); k text;
begin
  perform private.require_role(v, 'admin');
  for k in select jsonb_object_keys(p_values) loop
    if k not in ('app_name','app_url','work_start','work_end','work_days','auto_close_hours','helpdesk_email','email_category_id') then
      raise exception 'Pengaturan % tidak dikenal.', k;
    end if;
    update public.settings set value = p_values->>k where key = k;
  end loop;
  if private.setting('work_end')::int <= private.setting('work_start')::int then raise exception 'Jam selesai kerja harus setelah jam mulai.'; end if;
  return (select jsonb_object_agg(key, value) from public.settings);
end $$;

create function public.admin_save_holiday(p_date date, p_name text) returns void language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  perform private.require_role(v, 'admin');
  insert into public.holidays values (p_date, coalesce(nullif(trim(p_name), ''), 'Libur'))
  on conflict (holiday_date) do update set name = excluded.name;
end $$;

create function public.admin_delete_holiday(p_date date) returns void language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  perform private.require_role(v, 'admin');
  delete from public.holidays where holiday_date = p_date;
end $$;

create function public.save_kb(p_id bigint, p_title text, p_body text, p_keywords text, p_is_published boolean default true)
returns jsonb language plpgsql security definer set search_path = public, private as $$
declare v public.profiles := private.require_me(); r public.kb_articles;
begin
  if not private.is_lead(v) then raise exception 'Hanya untuk atasan.'; end if;
  if p_id is null then
    insert into public.kb_articles (title, body, keywords, is_published) values (trim(p_title), p_body, lower(coalesce(p_keywords, '')), p_is_published) returning * into r;
  else
    update public.kb_articles set title = trim(p_title), body = p_body, keywords = lower(coalesce(p_keywords, '')),
           is_published = p_is_published, updated_at = private.app_now() where id = p_id returning * into r;
  end if;
  return to_jsonb(r);
end $$;

create function public.delete_kb(p_id bigint) returns void language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  if not private.is_lead(v) then raise exception 'Hanya untuk atasan.'; end if;
  delete from public.kb_articles where id = p_id;
end $$;

create function public.save_canned(p_id bigint, p_title text, p_body text) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me(); r public.canned_responses;
begin
  if not private.is_staff(v) then raise exception 'Hanya untuk petugas.'; end if;
  if p_id is null then insert into public.canned_responses (title, body) values (trim(p_title), p_body) returning * into r;
  else update public.canned_responses set title = trim(p_title), body = p_body where id = p_id returning * into r; end if;
  return to_jsonb(r);
end $$;

create function public.delete_canned(p_id bigint) returns void language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  if not private.is_lead(v) then raise exception 'Hanya untuk atasan.'; end if;
  delete from public.canned_responses where id = p_id;
end $$;

create function public.save_announcement(p_title text, p_body text, p_days int default 1, p_broadcast boolean default false)
returns jsonb language plpgsql security definer set search_path = public, private as $$
declare v public.profiles := private.require_me(); r public.announcements; n int := 0;
begin
  if not private.is_lead(v) then raise exception 'Hanya untuk atasan.'; end if;
  if trim(coalesce(p_title, '')) = '' or trim(coalesce(p_body, '')) = '' then raise exception 'Judul dan isi wajib diisi.'; end if;
  insert into public.announcements (title, body, ends_at, created_by, created_at)
  values (trim(p_title), trim(p_body), case when p_days > 0 then private.app_now() + make_interval(days => p_days) end, v.id, private.app_now())
  returning * into r;
  if p_broadcast then
    perform private.mail(p.id, 'Pengumuman: ' || r.title, r.title, '<p style="white-space:pre-wrap">' || private.h(r.body) || '</p>', null, 'announcement')
       from public.profiles p where p.is_active and not p.is_blocked and p.email is not null and p.auth_user_id is not null;
    get diagnostics n = row_count;
  end if;
  return to_jsonb(r) || jsonb_build_object('broadcast_to', n);
end $$;

create function public.delete_announcement(p_id bigint) returns void language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  if not private.is_lead(v) then raise exception 'Hanya untuk atasan.'; end if;
  delete from public.announcements where id = p_id;
end $$;

create function public.block_email(p_email text, p_note text default null) returns void language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  if not private.is_lead(v) then raise exception 'Hanya untuk atasan.'; end if;
  insert into public.blocked_emails (email, note) values (lower(trim(p_email)), p_note) on conflict (email) do update set note = excluded.note;
  update public.profiles set is_blocked = true where email = lower(trim(p_email)) and role = 'requester';
end $$;

-- ---------------------------------------------------------------------
--  Job berkala: eskalasi, peringatan SLA, tutup otomatis, ringkasan pagi
-- ---------------------------------------------------------------------
create function private.run_escalations() returns int language plpgsql security definer
set search_path = public, private as $$
declare
  r record; v_now timestamptz := private.app_now(); waited numeric; target int; lvl int; v_to uuid; v_reason text;
  v_admin uuid; n int := 0; tk public.tickets;
begin
  select id into v_admin from public.profiles where role = 'admin' and is_active order by created_at limit 1;
  for r in
    select t.id, t.escalation_level, t.awaiting_since, t.first_response_at, t.assignee_id, t.requester_id,
           s.escalate_l1_hours l1, s.escalate_l2_hours l2, s.use_business_hours biz, d.supervisor_id, d.manager_id
      from public.tickets t join public.sla_policies s on s.priority = t.priority
      left join public.departments d on d.id = t.department_id
     where t.status in ('open','assigned','in_progress') and t.awaiting_since is not null and t.escalation_level < 2
     for update of t skip locked
  loop
    waited := private.elapsed(r.awaiting_since, v_now, r.biz);
    target := case when waited >= r.l2 then 2 when waited >= r.l1 then 1 else 0 end;
    for lvl in (r.escalation_level + 1)..target loop
      v_to := coalesce(case lvl when 1 then r.supervisor_id else r.manager_id end, v_admin);
      v_reason := case when r.first_response_at is null then 'Belum ada respon pertama' else 'Balasan pelapor belum ditanggapi' end ||
                  ' selama ' || private.dur_text(case lvl when 1 then r.l1 else r.l2 end, r.biz);
      update public.tickets set escalation_level = lvl, updated_at = v_now where id = r.id returning * into tk;
      insert into public.escalations (ticket_id, level, escalated_to, reason, created_at) values (r.id, lvl, v_to, v_reason, v_now);
      perform private.add_event(r.id, null, 'escalated', 'Eskalasi L' || lvl || ': ' || v_reason);
      perform private.mail(v_to, '[ESKALASI L' || lvl || '] ' || private.subject(tk),
        'Eskalasi level ' || lvl || ' (' || case lvl when 1 then 'Supervisor' else 'Manager' end || ')',
        '<p style="color:#b8322a"><b>' || private.h(v_reason) || '.</b></p>' || private.ticket_facts(tk) ||
        '<p>Pelapor: ' || private.h((select name from public.profiles where id = tk.requester_id)) || '</p>' || private.quote_html(tk.description),
        tk.id, 'escalation');
      if r.assignee_id is not null and r.assignee_id is distinct from v_to then
        perform private.mail(r.assignee_id, private.subject(tk), 'Tiket Anda dieskalasi ke ' || case lvl when 1 then 'Supervisor' else 'Manager' end,
          '<p>' || private.h(v_reason) || '. Segera respon pelapor.</p>' || private.ticket_facts(tk), tk.id, 'escalation_assignee');
      end if;
      perform private.mail(r.requester_id, private.subject(tk), 'Tiket Anda kami teruskan ke atasan',
        '<p>Tiket <b>' || tk.code || '</b> kami teruskan ke ' || case lvl when 1 then 'Supervisor' else 'Manager' end ||
        ' agar segera ditangani. Mohon maaf atas keterlambatannya.</p>', tk.id, 'escalation_requester');
      n := n + 1;
    end loop;
  end loop;
  return n;
end $$;

create function private.sla_warnings() returns int language plpgsql security definer
set search_path = public, private as $$
declare t public.tickets; n int := 0; v_now timestamptz := private.app_now();
begin
  for t in update public.tickets set sla_warning_sent = true
            where status in ('open','assigned','in_progress') and not sla_warning_sent and due_resolution_at is not null
              and v_now >= due_resolution_at - (due_resolution_at - created_at) * 0.2
           returning * loop
    perform private.mail(t.assignee_id, private.subject(t), 'SLA hampir habis',
      '<p>Batas penyelesaian: <b>' || private.fmt(t.due_resolution_at) || '</b></p>' || private.ticket_facts(t), t.id, 'sla_warning');
    n := n + 1;
  end loop;
  return n;
end $$;

create function private.auto_close() returns int language plpgsql security definer
set search_path = public, private as $$
declare t public.tickets; n int := 0; v_now timestamptz := private.app_now();
begin
  for t in update public.tickets set status = 'closed', closed_at = v_now, updated_at = v_now
            where status = 'resolved' and resolved_at <= v_now - make_interval(hours => private.setting('auto_close_hours')::int)
           returning * loop
    perform private.add_event(t.id, null, 'status', 'Ditutup otomatis: tidak ada konfirmasi ' || private.setting('auto_close_hours') || ' jam');
    n := n + 1;
  end loop;
  return n;
end $$;

create function private.daily_digest() returns int language plpgsql security definer
set search_path = public, private as $$
declare
  v_now timestamptz := private.app_now(); tz text := private.setting('timezone');
  v_local timestamp := v_now at time zone tz; d record; s record; n int := 0; uid uuid;
begin
  if not private.is_workday(v_local::date) or extract(hour from v_local) < private.setting('work_start')::int then return 0; end if;
  if private.setting('digest_date') = v_local::date::text then return 0; end if;
  insert into public.settings values ('digest_date', v_local::date::text) on conflict (key) do update set value = excluded.value;
  for d in select * from public.departments loop
    select count(*) filter (where status in ('open','assigned','in_progress','pending_user')) active,
           count(*) filter (where status = 'open' and assignee_id is null) unassigned,
           count(*) filter (where status in ('open','assigned','in_progress') and due_resolution_at < v_now) overdue,
           count(*) filter (where status in ('open','assigned','in_progress') and escalation_level > 0) escalated,
           count(*) filter (where created_at >= v_now - interval '1 day') created_24h,
           count(*) filter (where resolved_at >= v_now - interval '1 day') resolved_24h
      into s from public.tickets where department_id = d.id;
    for uid in select distinct x from unnest(array[d.supervisor_id, d.manager_id]) x where x is not null loop
      perform private.mail(uid, 'Ringkasan Helpdesk ' || d.name || ' — ' || private.fmt(v_now), 'Ringkasan pagi — ' || d.name,
        '<table style="border-collapse:collapse;font-size:15px">' ||
        '<tr><td style="padding:3px 24px 3px 0">Tiket aktif</td><td><b>' || s.active || '</b></td></tr>' ||
        '<tr><td style="padding:3px 24px 3px 0">Tanpa petugas</td><td>' || s.unassigned || '</td></tr>' ||
        '<tr><td style="padding:3px 24px 3px 0">Lewat SLA</td><td>' || s.overdue || '</td></tr>' ||
        '<tr><td style="padding:3px 24px 3px 0">Dieskalasi</td><td>' || s.escalated || '</td></tr>' ||
        '<tr><td style="padding:3px 24px 3px 0">24 jam terakhir</td><td>' || s.created_24h || ' masuk · ' || s.resolved_24h || ' selesai</td></tr></table>' ||
        case when coalesce(private.setting('app_url'), '') <> '' then '<p><a href="' || rtrim(private.setting('app_url'), '/') || '/#/dashboard">Buka dashboard</a></p>' else '' end,
        null, 'digest');
      n := n + 1;
    end loop;
  end loop;
  return n;
end $$;

create function private.run_jobs() returns jsonb language plpgsql security definer
set search_path = public, private as $$
begin
  return jsonb_build_object('escalations', private.run_escalations(), 'sla_warnings', private.sla_warnings(),
                            'auto_closed', private.auto_close(), 'digests', private.daily_digest());
end $$;

create function public.admin_run_jobs() returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v public.profiles := private.require_me();
begin
  perform private.require_role(v, 'admin');
  return private.run_jobs();
end $$;

-- ---------------------------------------------------------------------
--  Email (dipanggil Edge Function dengan service role key)
-- ---------------------------------------------------------------------
create function private.require_service() returns void language plpgsql stable as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then raise exception 'Hanya untuk layanan email.' using errcode = '42501'; end if;
end $$;

-- Email masuk ke kotak helpdesk -> tiket baru atau balasan tiket
create function public.email_inbound(p_from_email text, p_from_name text, p_subject text, p_body text,
                                     p_message_id text, p_attachments jsonb default '[]')
returns jsonb language plpgsql security definer set search_path = public, private as $$
declare
  e text := lower(trim(coalesce(p_from_email, ''))); p public.profiles; t public.tickets; v_code text;
  v_subject text; v_body text := trim(coalesce(p_body, '')); v_cat bigint;
begin
  perform private.require_service();
  if e = '' or e = lower(coalesce(private.setting('helpdesk_email'), '')) then return jsonb_build_object('action', 'ignored', 'reason', 'self'); end if;
  if exists (select 1 from public.blocked_emails where email = e) then return jsonb_build_object('action', 'ignored', 'reason', 'blocked'); end if;
  if p_message_id is not null and exists (select 1 from public.ticket_messages where email_message_id = p_message_id) then
    return jsonb_build_object('action', 'ignored', 'reason', 'duplicate');
  end if;
  p := private.find_or_create_profile(e, p_from_name);
  if p.is_blocked or not p.is_active then return jsonb_build_object('action', 'ignored', 'reason', 'blocked'); end if;

  v_subject := trim(regexp_replace(coalesce(p_subject, ''), '^\s*((re|fw|fwd|bls|balas|tr|aw)\s*:\s*)+', '', 'i'));
  v_code := substring(coalesce(p_subject, '') from (coalesce(private.setting('ticket_prefix'), 'TKT') || '-\d{4}-\d{3,}'));
  if v_code is not null then
    select * into t from public.tickets where upper(code) = upper(v_code) for update;
  end if;

  if t.id is not null and t.status not in ('closed','cancelled') and (t.requester_id = p.id or private.can_manage(p, t)) then
    if t.requester_id <> p.id then   -- petugas membalas lewat email
      perform private.agent_message(t, p, v_body, false, p_attachments, 'email', p_message_id);
      return jsonb_build_object('action', 'agent_reply', 'code', t.code);
    end if;
    if t.status = 'resolved' and v_body ~* '^\s*(selesai|sudah|sudah selesai|sudah beres|beres|ok sudah|terima kasih,? sudah)\y' then
      insert into public.ticket_messages (ticket_id, author_id, author_type, body, source, email_message_id, created_at)
      values (t.id, p.id, 'requester', left(v_body, 10000), 'email', p_message_id, private.app_now());
      update public.tickets set status = 'closed', closed_at = private.app_now(), updated_at = private.app_now() where id = t.id;
      perform private.add_event(t.id, p.id, 'status', 'Dikonfirmasi selesai oleh pelapor lewat email');
      return jsonb_build_object('action', 'closed', 'code', t.code);
    end if;
    perform private.requester_message(t, p, v_body, p_attachments, 'email', p_message_id);
    return jsonb_build_object('action', 'requester_reply', 'code', t.code);
  end if;

  if length(v_body) < 5 and length(v_subject) >= 5 then v_body := v_subject; end if;
  if length(v_body) < 5 then return jsonb_build_object('action', 'ignored', 'reason', 'empty'); end if;
  v_cat := nullif(private.setting('email_category_id'), '')::bigint;
  if v_cat is not null and not exists (select 1 from public.categories where id = v_cat and is_active) then v_cat := null; end if;
  t := private.create_ticket_core(p, v_cat,
         coalesce(case when t.id is not null then 'Lanjutan ' || t.code || ': ' end, '') || coalesce(nullif(v_subject, ''), left(v_body, 80)),
         v_body, null, 'email', p_attachments, p.id, p_message_id);
  return jsonb_build_object('action', 'created', 'code', t.code, 'ticket_id', t.id);
end $$;

-- Ambil email yang menunggu dikirim
create function public.mail_claim(p_limit int default 20) returns jsonb language plpgsql security definer
set search_path = public, private as $$
declare v_out jsonb;
begin
  perform private.require_service();
  with claimed as (
    update public.email_outbox set status = 'sending', attempts = attempts + 1, updated_at = now()
     where id in (select id from public.email_outbox
                   where status = 'pending' or (status = 'sending' and updated_at < now() - interval '10 minutes')
                   order by id limit least(coalesce(p_limit, 20), 100) for update skip locked)
    returning *)
    select coalesce(jsonb_agg(to_jsonb(c) order by c.id), '[]') into v_out from claimed c;
  return v_out;
end $$;

create function public.mail_mark(p_id bigint, p_ok boolean, p_error text default null) returns void language plpgsql security definer
set search_path = public, private as $$
begin
  perform private.require_service();
  update public.email_outbox set
    status = case when p_ok then 'sent' when attempts >= 5 then 'failed' else 'pending' end,
    sent_at = case when p_ok then now() end, last_error = left(p_error, 1000), updated_at = now()
   where id = p_id;
end $$;

-- ---------------------------------------------------------------------
--  Login: hubungkan akun Google/Microsoft dengan profil berdasarkan email
-- ---------------------------------------------------------------------
create function private.handle_new_auth_user() returns trigger language plpgsql security definer
set search_path = public, private as $$
declare e text := lower(new.email); v public.profiles;
begin
  if e is null then return new; end if;
  select * into v from public.profiles where email = e;
  if v.id is not null then
    update public.profiles set auth_user_id = new.id where id = v.id and auth_user_id is null;
  else
    insert into public.profiles (auth_user_id, email, name, role)
    values (new.id, e, coalesce(nullif(new.raw_user_meta_data->>'full_name', ''), nullif(new.raw_user_meta_data->>'name', ''), split_part(e, '@', 1)), 'requester');
  end if;
  return new;
end $$;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function private.handle_new_auth_user();

-- Jadikan seseorang admin (jalankan di SQL Editor): select private.make_admin('email@anda.com', 'Nama Anda');
create function private.make_admin(p_email text, p_name text default 'Administrator') returns text language plpgsql security definer
set search_path = public, private as $$
begin
  insert into public.profiles (email, name, role) values (lower(trim(p_email)), p_name, 'admin')
  on conflict (email) do update set role = 'admin', is_active = true, is_blocked = false;
  return 'OK: ' || lower(trim(p_email)) || ' sekarang admin. Login di web dengan akun Google/Microsoft yang memakai email ini.';
end $$;

-- ---------------------------------------------------------------------
--  Lampiran (Supabase Storage, bucket privat "attachments")
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit)
values ('attachments', 'attachments', false, 10485760)
on conflict (id) do nothing;

create function private.can_read_attachment(p_name text) returns boolean language sql stable security definer
set search_path = public, private as $$
  select p_name like 'u/' || auth.uid()::text || '/%'
      or exists (select 1 from public.ticket_messages m join public.tickets t on t.id = m.ticket_id
                  where m.attachments @> jsonb_build_array(jsonb_build_object('path', p_name))
                    and private.can_view(private.me(), t)
                    and (not m.is_internal or private.can_manage(private.me(), t)))
$$;

create policy "Unggah lampiran ke folder sendiri" on storage.objects for insert to authenticated
  with check (bucket_id = 'attachments' and (storage.foldername(name))[1] = 'u' and (storage.foldername(name))[2] = auth.uid()::text);
create policy "Baca lampiran tiket yang boleh dilihat" on storage.objects for select to authenticated
  using (bucket_id = 'attachments' and private.can_read_attachment(name));

-- ---------------------------------------------------------------------
--  Hak akses fungsi
-- ---------------------------------------------------------------------
revoke execute on all functions in schema private from public;
grant usage on schema private to authenticated;
grant execute on function private.can_read_attachment(text) to authenticated;
grant execute on function private.me() to authenticated;
grant execute on function private.can_view(public.profiles, public.tickets) to authenticated;
grant execute on function private.can_manage(public.profiles, public.tickets) to authenticated;

revoke execute on all functions in schema public from public, anon;
grant execute on all functions in schema public to authenticated, service_role;
revoke execute on function public.email_inbound(text, text, text, text, text, jsonb) from authenticated;
revoke execute on function public.mail_claim(int) from authenticated;
revoke execute on function public.mail_mark(bigint, boolean, text) from authenticated;

-- ---------------------------------------------------------------------
--  Data awal (silakan ubah lewat menu Pengaturan di web)
-- ---------------------------------------------------------------------
insert into public.settings (key, value) values
  ('app_name', 'Helpdesk'),
  ('app_url', ''),                                   -- isi alamat web, mis. https://helpdesk.perusahaan.co.id
  ('timezone', 'Asia/Jakarta'),
  ('work_start', '8'),
  ('work_end', '17'),
  ('work_days', '1,2,3,4,5'),                        -- 0=Minggu ... 6=Sabtu
  ('ticket_prefix', 'TKT'),
  ('auto_close_hours', '72'),
  ('helpdesk_email', 'helpdesk@perusahaan.co.id'),
  ('email_category_id', ''),
  ('digest_date', '');

-- 1 hari kerja = 9 jam (08.00–17.00)
insert into public.sla_policies values
  ('critical', 1, 8, 4, 8, false),
  ('high', 4, 18, 9, 18, true),
  ('medium', 9, 45, 18, 36, true),
  ('low', 18, 72, 27, 45, true);

insert into public.departments (name) values ('IT Support'), ('HR & General Affair'), ('Finance');

insert into public.categories (name, department_id, default_priority, sort_order) values
  ('Laptop / PC', 1, 'medium', 1), ('Jaringan & Internet', 1, 'high', 2), ('Email & Akun', 1, 'medium', 3),
  ('Aplikasi / ERP', 1, 'high', 4), ('Printer', 1, 'low', 5), ('Lainnya', 1, 'medium', 6),
  ('Cuti & Absensi', 2, 'medium', 7), ('Fasilitas Kantor', 2, 'low', 8),
  ('Reimburse', 3, 'medium', 9), ('Gaji & Slip', 3, 'high', 10);
update public.settings set value = (select id::text from public.categories where name = 'Lainnya') where key = 'email_category_id';

insert into public.kb_articles (title, body, keywords) values
  ('Lupa password email', 'Buka halaman reset password, masukkan email kantor, lalu ikuti kode yang dikirim ke nomor HP terdaftar. Password baru minimal 10 karakter.', 'password,lupa,email,reset,akun,login'),
  ('WiFi kantor tidak bisa tersambung', E'1) Pilih jaringan WiFi kantor.\n2) Login memakai email dan password kantor.\n3) Bila gagal, pilih "Forget network" lalu sambungkan ulang.\n4) Pastikan tanggal & jam laptop benar.', 'wifi,internet,jaringan,koneksi,sinyal,konek'),
  ('Printer tidak mencetak', 'Cek kertas & tinta, matikan-nyalakan printer, lalu hapus antrian cetak di Settings > Printers. Pastikan memilih printer lantai yang benar.', 'printer,cetak,print,kertas,macet'),
  ('Cara mengajukan cuti', 'Ajukan cuti di aplikasi HRIS menu Cuti > Pengajuan minimal 3 hari kerja sebelumnya. Persetujuan dilakukan atasan langsung.', 'cuti,izin,libur,hris');

insert into public.canned_responses (title, body) values
  ('Sedang dicek', 'Terima kasih, laporan Anda sedang kami cek. Kami kabari perkembangannya secepatnya.'),
  ('Minta screenshot', 'Mohon kirimkan foto/screenshot pesan error yang muncul agar kami bisa menganalisa lebih cepat.'),
  ('Remote session', 'Kami akan melakukan remote ke perangkat Anda. Mohon siapkan AnyDesk dan kirimkan ID-nya.'),
  ('Sudah ditangani', 'Masalah sudah kami tangani. Silakan dicoba kembali, lalu konfirmasi apakah sudah teratasi.');

insert into public.holidays values ('2026-12-25', 'Hari Raya Natal'), ('2027-01-01', 'Tahun Baru Masehi');

-- Selesai. Langkah berikutnya: jadikan diri Anda admin, contoh:
--   select private.make_admin('emailanda@gmail.com', 'Nama Anda');

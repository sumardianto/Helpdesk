-- Tiruan minimal lingkungan Supabase (auth, storage, peran) untuk uji di PostgreSQL lokal.
-- TIDAK dipakai di Supabase sungguhan.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
end $$;
grant usage on schema public to anon, authenticated, service_role;

create schema auth;
create table auth.users (
  id uuid primary key default gen_random_uuid(),
  email text,
  raw_user_meta_data jsonb not null default '{}'
);
create function auth.uid() returns uuid language sql stable as $$
  select nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb->>'sub', '')::uuid
$$;
create function auth.role() returns text language sql stable as $$
  select nullif(current_setting('request.jwt.claims', true), '')::jsonb->>'role'
$$;
grant usage on schema auth to anon, authenticated, service_role;

create schema storage;
create table storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint);
create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text);
alter table storage.objects enable row level security;
grant usage on schema storage to authenticated, service_role;
grant select, insert on storage.objects to authenticated;
create function storage.foldername(name text) returns text[] language sql immutable as $$
  select (string_to_array(name, '/'))[1:array_length(string_to_array(name, '/'), 1) - 1]
$$;

-- Bantuan uji: jalankan SQL sebagai pengguna login (peran authenticated) atau service role
create schema test;
create function test.call(p_email text, p_sql text) returns jsonb language plpgsql as $$
declare r jsonb; uid uuid;
begin
  select id into uid from auth.users where email = p_email;
  if uid is null then
    insert into auth.users (email, raw_user_meta_data)
    values (p_email, jsonb_build_object('full_name', initcap(split_part(p_email, '@', 1)))) returning id into uid;
  end if;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', uid, 'role', 'authenticated')::text, true);
  set local role authenticated;
  execute 'select to_jsonb((' || p_sql || '))' into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return r;
end $$;

create function test.service(p_sql text) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  set local role service_role;
  execute 'select to_jsonb((' || p_sql || '))' into r;
  reset role;
  perform set_config('request.jwt.claims', '', true);
  return r;
end $$;

-- Mengembalikan pesan error (atau null bila tidak error)
create function test.err(p_email text, p_sql text) returns text language plpgsql as $$
begin
  if p_email is null then perform test.service(p_sql); else perform test.call(p_email, p_sql); end if;
  return null;
exception when others then
  return sqlerrm;
end $$;

create function test.anon(p_sql text) returns text language plpgsql as $$
begin
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  set local role anon;
  execute 'select (' || p_sql || ')';
  reset role;
  return null;
exception when others then
  return sqlerrm;
end $$;

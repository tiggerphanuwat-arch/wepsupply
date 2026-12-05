-- =====================================================================
--  Guide Focus Tigger — ระบบพนักงานและสิทธิ์ (Supabase โปรเจ็ค sahai-daily-pay)
--  ลูกน้องส่งคำขอเอง → เจ้าของติ๊กสิทธิ์ → เข้าแอปด้วยรหัสพนักงาน 4 หลัก + PIN 4 หลัก
--  ล็อกที่ฐานข้อมูล: พนักงานแตะได้เฉพาะส่วนที่ได้รับสิทธิ์ · เลิกจ้าง = ปิดบัญชี เก็บประวัติไว้
--  รันซ้ำได้ (ปลอดภัย)
-- =====================================================================
create extension if not exists pgcrypto with schema extensions;

create sequence if not exists public.gft_emp_seq;
create table if not exists public.gft_emp (
  id          text primary key check (id ~ '^\d{4}$'),         -- รหัสพนักงาน 0001, 0002 ...
  user_id     uuid unique references auth.users(id) on delete cascade,
  name        text not null,
  nick        text,
  phone       text,
  status      text not null default 'pending' check (status in ('pending','active','closed')),
  perms       jsonb not null default '{}'::jsonb,              -- {"bar":["count"],"acct":["submit"],"resv":["queue","book"]}
  created_at  timestamptz not null default now(),
  approved_at timestamptz,
  closed_at   timestamptz
);
alter table public.gft_emp enable row level security;
revoke all on public.gft_emp from anon, authenticated;
grant select on public.gft_emp to authenticated;
revoke all on sequence public.gft_emp_seq from anon, authenticated;

-- เจ้าของตัวจริง (รหัสเห็นทั้งหมด) เท่านั้นที่จัดการพนักงานได้
create or replace function public.gft_is_boss() returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_owner() and coalesce(auth.jwt() ->> 'email', '') <> 'limited@owner.example.com'
$$;

drop policy if exists gft_emp_read on public.gft_emp;
create policy gft_emp_read on public.gft_emp for select to authenticated
  using (user_id = auth.uid() or public.gft_is_boss());

-- ข้อมูลของตัวเอง (null = ไม่ใช่บัญชีพนักงานระบบใหม่)
create or replace function public.gft_me() returns jsonb
language sql stable security definer set search_path = public as $$
  select to_jsonb(e) - 'user_id' from public.gft_emp e where e.user_id = auth.uid()
$$;

-- ขอเลขรหัสพนักงานใหม่ตอนส่งคำขอ
create or replace function public.gft_new_id() returns text
language sql volatile security definer set search_path = public as $$
  select lpad(nextval('public.gft_emp_seq')::text, 4, '0')
$$;

create or replace function public.gft_can(p_area text, p_perm text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.gft_emp where user_id = auth.uid() and status = 'active' and perms -> p_area ? p_perm)
$$;

-- เจ้าของบันทึกข้อมูล + สิทธิ์ + สถานะ แล้วซิงก์สิทธิ์ไปยังแต่ละระบบ
create or replace function public.gft_emp_save(p_id text, p_name text, p_nick text, p_phone text, p_perms jsonb, p_status text) returns void
language plpgsql volatile security definer set search_path = public, auth as $$
declare e public.gft_emp; nm text;
begin
  if not public.gft_is_boss() then raise exception 'not_allowed'; end if;
  if p_status not in ('pending','active','closed') then raise exception 'bad_status'; end if;
  update public.gft_emp set
      name  = coalesce(nullif(left(trim(p_name), 60), ''), name),
      nick  = nullif(left(trim(coalesce(p_nick, '')), 30), ''),
      phone = nullif(left(trim(coalesce(p_phone, '')), 20), ''),
      perms = coalesce(p_perms, '{}'::jsonb),
      status = p_status,
      approved_at = case when p_status = 'active' and approved_at is null then now() else approved_at end,
      closed_at = case when p_status = 'closed' then coalesce(closed_at, now()) else null end
    where id = p_id returning * into e;
  if not found then raise exception 'not_found'; end if;
  nm := left(coalesce(e.nick, e.name), 60);
  -- รายรับรายจ่าย: ส่งค่าใช้จ่าย = มีชื่อในแอปแบบพนักงาน
  if e.status = 'active' and e.perms -> 'acct' ? 'submit' then
    insert into public.profiles (id, name, role) values (e.user_id, nm, 'staff')
      on conflict (id) do update set name = excluded.name where public.profiles.role = 'staff';
  else
    delete from public.profiles where id = e.user_id and role = 'staff';
  end if;
  -- สต็อกบาร์: ดูสรุป / รายเดือน / แก้รายการสินค้า ใช้สิทธิ์ผู้ดูแลสต็อก
  if e.status = 'active' and e.perms -> 'bar' ?| array['sum','month','items'] then
    insert into public.bar_owners (user_id, name) values (e.user_id, nm)
      on conflict (user_id) do update set name = excluded.name;
  else
    delete from public.bar_owners where user_id = e.user_id;
  end if;
  if e.status <> 'active' or not (e.perms -> 'bar' ? 'count') then
    delete from public.bar_sessions where emp_id = e.id;
  end if;
  -- เลิกจ้าง: เด้งออกทุกเครื่อง
  if e.status = 'closed' then
    delete from auth.sessions where user_id = e.user_id;
  end if;
  update auth.users set banned_until = case when e.status = 'closed' then '2999-01-01'::timestamptz else null end where id = e.user_id;
end $$;

-- เจ้าของตั้ง PIN ใหม่ให้ (ลืม PIN)
create or replace function public.gft_emp_pin(p_id text, p_pin text) returns void
language plpgsql volatile security definer set search_path = public, auth, extensions as $$
begin
  if not public.gft_is_boss() then raise exception 'not_allowed'; end if;
  if p_pin is null or p_pin !~ '^\d{4}$' then raise exception 'bad_pin'; end if;
  update auth.users set encrypted_password = crypt('emp:' || p_pin || ':gft', gen_salt('bf'))
   where id = (select user_id from public.gft_emp where id = p_id);
  if not found then raise exception 'not_found'; end if;
end $$;

-- ลบคำขอที่ยังไม่อนุมัติ
create or replace function public.gft_emp_reject(p_id text) returns void
language plpgsql volatile security definer set search_path = public, auth as $$
begin
  if not public.gft_is_boss() then raise exception 'not_allowed'; end if;
  delete from auth.users where id = (select user_id from public.gft_emp where id = p_id and status = 'pending');
  delete from public.gft_emp where id = p_id and status = 'pending';
end $$;

revoke all on function public.gft_emp_save(text,text,text,text,jsonb,text), public.gft_emp_pin(text,text), public.gft_emp_reject(text) from public, anon;
grant execute on function public.gft_is_boss(), public.gft_me(), public.gft_can(text,text),
  public.gft_emp_save(text,text,text,text,jsonb,text), public.gft_emp_pin(text,text), public.gft_emp_reject(text) to authenticated;
grant execute on function public.gft_new_id() to anon, authenticated;

-- ---------- แอปรายรับรายจ่าย (ตาราง docs) ----------
-- บัญชีพนักงานระบบใหม่: แตะได้เฉพาะส่วนที่ได้สิทธิ์ (บัญชีเดิมไม่ได้รับผลกระทบ)
create or replace function public.gft_docs_ok(p_coll text, p_path text) returns boolean
language sql stable security definer set search_path = public as $$
  select case when not exists(select 1 from public.gft_emp where user_id = auth.uid()) then true
  else exists(select 1 from public.gft_emp e where e.user_id = auth.uid() and e.status = 'active' and (
       p_coll = 'public'
    or (e.perms -> 'acct' ? 'submit' and (p_path = 'requests/' || auth.uid() or p_coll = 'requests/' || auth.uid() || '/items'))
    or (e.perms -> 'resv' ?| array['queue','book'] and p_coll in ('resv','queue'))))
  end
$$;
grant execute on function public.gft_docs_ok(text,text) to authenticated;
drop policy if exists docs_emp_scope on public.docs;
create policy docs_emp_scope on public.docs as restrictive for all to authenticated
  using (public.gft_docs_ok(coll, path)) with check (public.gft_docs_ok(coll, path));
-- โต๊ะจอง / รอคิว สำหรับพนักงานที่ได้สิทธิ์
drop policy if exists docs_emp_resv on public.docs;
create policy docs_emp_resv on public.docs for all to authenticated
  using (coll in ('resv','queue') and (public.gft_can('resv','queue') or public.gft_can('resv','book')))
  with check (coll in ('resv','queue') and (public.gft_can('resv','queue') or public.gft_can('resv','book')));

-- ---------- สต็อกบาร์ ----------
alter table public.bar_sessions add column if not exists emp_id text;

-- พนักงานระบบใหม่ที่ได้สิทธิ์นับสต็อก ขอ token ของแอปสต็อก
create or replace function public.bar_emp_login() returns jsonb
language plpgsql volatile security definer set search_path = public, extensions as $$
declare e public.gft_emp; t text; nm text;
begin
  select * into e from public.gft_emp where user_id = auth.uid() and status = 'active';
  if not found or not (e.perms -> 'bar' ? 'count') then return jsonb_build_object('error', 'no_bar'); end if;
  nm := left(coalesce(e.nick, e.name), 30);
  delete from public.bar_sessions where expires_at < now();
  t := encode(gen_random_bytes(24), 'hex');
  insert into public.bar_sessions (token, staff_id, guest_name, emp_id, expires_at) values (t, null, nm, e.id, now() + interval '30 days');
  return jsonb_build_object('token', t, 'name', nm);
end $$;
revoke all on function public.bar_emp_login() from public, anon;
grant execute on function public.bar_emp_login() to authenticated;

-- ตรวจ token: พนักงานระบบใหม่ต้องยังทำงานอยู่และยังมีสิทธิ์นับสต็อก
create or replace function public.bar_who(p_token text) returns public.bar_staff
language plpgsql stable security definer set search_path = public as $$
declare s public.bar_staff; g text; eid text;
begin
  select guest_name, emp_id into g, eid from public.bar_sessions where token = p_token and expires_at > now();
  if eid is not null and not exists(select 1 from public.gft_emp where id = eid and status = 'active' and perms -> 'bar' ? 'count') then
    raise exception 'bad_token'; end if;
  if g is not null then s.name := g; s.active := true; return s; end if;
  select st.* into s from public.bar_sessions se join public.bar_staff st on st.id = se.staff_id
   where se.token = p_token and se.expires_at > now() and st.active;
  if not found then raise exception 'bad_token'; end if;
  return s;
end $$;
revoke all on function public.bar_who(text) from public, anon, authenticated;

-- เปลี่ยนรหัสร้าน: ให้ออกเฉพาะคนมาแทน ไม่กระทบพนักงานระบบใหม่
create or replace function public.bar_set_shop_pin(p_pin text) returns void
language plpgsql volatile security definer set search_path = public, extensions as $$
begin
  if not public.bar_is_owner() then raise exception 'not_allowed'; end if;
  if p_pin is not null and p_pin !~ '^\d{6}$' then raise exception 'bad_shop_pin'; end if;
  delete from public.bar_sessions where guest_name is not null and emp_id is null;
  if p_pin is null then delete from public.bar_shop where id;
  else insert into public.bar_shop (id, pin_hash) values (true, crypt(p_pin, gen_salt('bf')))
       on conflict (id) do update set pin_hash = excluded.pin_hash, fails = 0, locked_until = null;
  end if;
end $$;

-- สิทธิ์ที่ติ๊กในสต็อกบาร์ (tabs) ส่งไปให้แอปซ่อนแท็บที่ไม่ได้รับสิทธิ์
create or replace function public.bar_me() returns jsonb
language sql stable security definer set search_path = public as $$
  select case
    when public.is_owner() then jsonb_build_object('name', 'เจ้าของ', 'main', true)
    when exists(select 1 from public.gft_emp e join public.bar_owners b on b.user_id = e.user_id where e.user_id = auth.uid() and e.status = 'active')
      then (select jsonb_build_object('name', coalesce(e.nick, e.name), 'main', false, 'tabs', coalesce(e.perms -> 'bar', '[]'::jsonb)) from public.gft_emp e where e.user_id = auth.uid())
    else (select jsonb_build_object('name', name, 'main', false) from public.bar_owners where user_id = auth.uid())
  end
$$;

-- ผู้ดูแลสต็อกแบบเดิมเท่านั้นที่ถูกบล็อกจาก docs (พนักงานระบบใหม่ใช้กฎ docs_emp_scope แทน)
create or replace function public.bar_only() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.bar_owners where user_id = auth.uid()) and not public.is_owner()
     and not exists(select 1 from public.gft_emp where user_id = auth.uid())
$$;

-- ---------- ตัวรับสมัคร: ของเดิมทุกบรรทัด + เพิ่ม kind = 'emp' ----------
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path to 'public', 'auth' as $function$
declare m jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  code text := m ->> 'code'; kind text := m ->> 'kind';
  nm text := coalesce(nullif(trim(m ->> 'name'), ''), 'พนักงาน'); r text; eid text;
begin
  if kind = 'emp' then
    eid := m ->> 'id';
    if eid is null or eid !~ '^\d{4}$' or eid::int > (select last_value from public.gft_emp_seq)
       or lower(new.email) is distinct from ('emp' || eid || '@gft.example.com') then raise exception 'emp_bad'; end if;
    insert into public.gft_emp (id, user_id, name, nick, phone)
    values (eid, new.id, left(nm, 60), nullif(left(trim(coalesce(m ->> 'nick', '')), 30), ''), nullif(left(trim(coalesce(m ->> 'phone', '')), 20), ''));
    return new;
  end if;
  if kind = 'bar_owner' then
    if code is null or upper(trim(code)) is distinct from (select value from public.bar_secrets where key = 'owner_code') then raise exception 'bar_code_invalid'; end if;
    insert into public.bar_owners (user_id, name) values (new.id, left(coalesce(nullif(split_part(new.email, '@', 1), ''), 'ผู้ดูแลสต็อก'), 60));
    update auth.users set raw_user_meta_data = raw_user_meta_data - 'code' where id = new.id;
    return new;
  end if;
  if kind = 'owner' then
    if code is null or code is distinct from (select value from public.app_secrets where key = 'owner_code') then raise exception 'owner_code_invalid'; end if;
    r := 'owner';
  elsif kind = 'staff' then
    if code is null or code is distinct from (select value from public.app_secrets where key = 'invite_code') then raise exception 'invite_code_invalid'; end if;
    r := 'staff';
  else
    raise exception 'signup_not_allowed';
  end if;
  insert into public.profiles (id, name, role) values (new.id, left(nm, 60), r);
  update auth.users set raw_user_meta_data = raw_user_meta_data - 'code' where id = new.id;
  return new;
end $function$;

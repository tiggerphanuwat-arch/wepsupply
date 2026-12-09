-- =====================================================================
--  ผู้จัดการ: สมัครด้วยชื่อเล่น + PIN 4 หลัก ไม่มีรหัสประจำตัวให้เห็น
--  เลขภายในเป็นชุดแยก 9001-9999 (ไม่ไปต่อจากพนักงาน 0001...) · รันต่อจาก setup-staff.sql และ setup-asst.sql · รันซ้ำได้
-- =====================================================================
create sequence if not exists public.gft_mgr_seq start 9001 minvalue 9001 maxvalue 9999;
revoke all on sequence public.gft_mgr_seq from anon, authenticated;
create or replace function public.gft_new_mgr_id() returns text
language sql volatile security definer set search_path = public as $$ select nextval('public.gft_mgr_seq')::text $$;
grant execute on function public.gft_new_mgr_id() to anon, authenticated;

create or replace function public.gft_emp_pin(p_id text, p_pin text) returns void
language plpgsql volatile security definer set search_path = public, auth, extensions as $$
begin
  if not public.gft_is_boss() then raise exception 'not_allowed'; end if;
  if p_pin is null or p_pin !~ '^\d{4}$' then raise exception 'bad_pin'; end if;
  update auth.users set encrypted_password = crypt((case when p_id >= '9000' then 'mgr:' else 'emp:' end) || p_pin || ':gft', gen_salt('bf'))
   where id = (select user_id from public.gft_emp where id = p_id);
  if not found then raise exception 'not_found'; end if;
end $$;
revoke all on function public.gft_emp_pin(text,text) from public, anon;
grant execute on function public.gft_emp_pin(text,text) to authenticated;

create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path to 'public', 'auth' as $function$
declare m jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  code text := m ->> 'code'; kind text := m ->> 'kind';
  nm text := coalesce(nullif(trim(m ->> 'name'), ''), 'พนักงาน'); r text; eid text;
begin
  if kind = 'mgr' then
    eid := m ->> 'id';
    if eid is null or eid !~ '^9\d{3}$' or eid::int > (select last_value from public.gft_mgr_seq)
       or lower(new.email) !~ '^m[0-9a-f]{24}@mgr\.example\.com$' then raise exception 'emp_bad'; end if;
    insert into public.gft_emp (id, user_id, name, nick, phone)
    values (eid, new.id, left(nm, 60), nullif(left(trim(coalesce(m ->> 'nick', '')), 30), ''), nullif(left(trim(coalesce(m ->> 'phone', '')), 20), ''));
    return new;
  end if;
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

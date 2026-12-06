-- =====================================================================
--  ผู้ช่วยเจ้าของ: พนักงานที่เจ้าของติ๊กให้เปิดหน้ารายรับรายจ่ายได้ (สิทธิ์ acct.t_inbox / t_day / t_oth / t_rev / t_mon / t_sum / t_dir)
--  รันต่อจาก setup-staff.sql · รันซ้ำได้
--  หมายเหตุ: ซ่อมหน้าที่ไม่ได้ติ๊กที่หน้าจอ ไม่ได้ล็อกรายหน้าที่ฐานข้อมูล
-- =====================================================================
create or replace function public.gft_is_boss() returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_owner()
     and coalesce(auth.jwt() ->> 'email', '') <> 'limited@owner.example.com'
     and not exists (select 1 from public.gft_emp where user_id = auth.uid())
$$;

-- ผู้ช่วยเจ้าของไม่ได้สิทธิ์ผู้ดูแลสต็อกบาร์อัตโนมัติ
create or replace function public.bar_is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select (public.is_owner() and not exists (select 1 from public.gft_emp where user_id = auth.uid()))
      or exists (select 1 from public.bar_owners where user_id = auth.uid())
$$;

create or replace function public.gft_docs_ok(p_coll text, p_path text) returns boolean
language sql stable security definer set search_path = public as $$
  select case when not exists(select 1 from public.gft_emp where user_id = auth.uid()) then true
  else exists(select 1 from public.gft_emp e where e.user_id = auth.uid() and e.status = 'active' and (
       p_coll = 'public'
    or e.perms -> 'acct' ?| array['t_inbox','t_day','t_oth','t_rev','t_mon','t_sum','t_dir']
    or (e.perms -> 'acct' ? 'submit' and (p_path = 'requests/' || auth.uid() or p_coll = 'requests/' || auth.uid() || '/items'))
    or (e.perms -> 'resv' ?| array['queue','book'] and p_coll in ('resv','queue'))))
  end
$$;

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
  -- รายรับรายจ่าย: ผู้ช่วยเจ้าของ (ติ๊กเปิดหน้า) = owner · ส่งค่าใช้จ่าย = staff
  if e.status = 'active' and e.perms -> 'acct' ?| array['t_inbox','t_day','t_oth','t_rev','t_mon','t_sum','t_dir'] then
    insert into public.profiles (id, name, role) values (e.user_id, nm, 'owner')
      on conflict (id) do update set name = excluded.name, role = 'owner';
  elsif e.status = 'active' and e.perms -> 'acct' ? 'submit' then
    insert into public.profiles (id, name, role) values (e.user_id, nm, 'staff')
      on conflict (id) do update set name = excluded.name, role = 'staff';
  else
    delete from public.profiles where id = e.user_id;
  end if;
  if e.status = 'active' and e.perms -> 'bar' ?| array['sum','month','items'] then
    insert into public.bar_owners (user_id, name) values (e.user_id, nm)
      on conflict (user_id) do update set name = excluded.name;
  else
    delete from public.bar_owners where user_id = e.user_id;
  end if;
  if e.status <> 'active' or not (e.perms -> 'bar' ? 'count') then
    delete from public.bar_sessions where emp_id = e.id;
  end if;
  if e.status = 'closed' then
    delete from auth.sessions where user_id = e.user_id;
  end if;
  update auth.users set banned_until = case when e.status = 'closed' then '2999-01-01'::timestamptz else null end where id = e.user_id;
end $$;
revoke all on function public.gft_emp_save(text,text,text,text,jsonb,text) from public, anon;
grant execute on function public.gft_emp_save(text,text,text,text,jsonb,text) to authenticated;

-- =====================================================================
--  Guide Focus Tigger — สต็อกครัว (ครัวปลาทอด)  · รันต่อจาก setup-staff.sql · รันซ้ำได้
--  1 แถว = 1 ครัว 1 วัน  data = {"cold":{"ขาหมู":{"in":5,"out":4}}, "front":{...}, "order":{...}}
--  สิทธิ์พนักงาน: perms.kitchen (ครัวปลาทอด) / perms.wok (ครัวผัด) = ["count"] กรอกสต็อก (วันนี้ / เมื่อวาน) · ["sum"] ดูหน้าเจ้าของ
-- =====================================================================
create table if not exists public.kc_day (
  kitchen    text not null default 'fry',
  day        date not null,
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  updated_by text,
  primary key (kitchen, day)
);
alter table public.kc_day enable row level security;
revoke all on public.kc_day from anon, authenticated;
grant select on public.kc_day to authenticated;

create or replace function public.kc_can() returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_owner() or public.gft_can('kitchen','count') or public.gft_can('kitchen','sum') or public.gft_can('wok','count') or public.gft_can('wok','sum')
$$;

drop policy if exists kc_day_read on public.kc_day;
create policy kc_day_read on public.kc_day for select to authenticated using (
  public.is_owner() or public.gft_can(case kitchen when 'wok' then 'wok' else 'kitchen' end,'count') or public.gft_can(case kitchen when 'wok' then 'wok' else 'kitchen' end,'sum'));

-- กรอกทีละช่อง (ไม่ทับกันเมื่อหลายคนกรอกพร้อมกัน) · p_val = null คือลบช่องนั้น
-- 2026-12-15: เพิ่มครัวผัด (kitchen='wok', สิทธิ์ perms.wok = count / sum)
-- 2026-12-14: ตัวเลขใส่ทศนิยมได้ (เช่น 5.7 กก.) จึงเปลี่ยนจาก integer เป็น numeric
drop function if exists public.kc_set(text,date,text,text,text,integer);
create or replace function public.kc_set(p_kitchen text, p_day date, p_sheet text, p_item text, p_field text, p_val numeric) returns void
language plpgsql volatile security definer set search_path = public as $$
declare nm text; boss boolean := public.is_owner(); today date := (now() at time zone 'Asia/Bangkok')::date;
begin
  if p_kitchen not in ('fry','wok') then raise exception 'bad_kitchen'; end if;
  if not (boss or public.gft_can(case p_kitchen when 'wok' then 'wok' else 'kitchen' end,'count')) then raise exception 'not_allowed'; end if;
  if p_sheet not in ('cold','front','order') or p_field not in ('in','out','buy','left','start','x','oth') then raise exception 'bad_field'; end if;
  if p_item is null or length(p_item) not between 1 and 60 then raise exception 'bad_item'; end if;
  if p_val is not null and (p_val < 0 or p_val > 100000) then raise exception 'bad_val'; end if;
  if p_day > today or (not boss and p_day < today - 1) then raise exception 'bad_day'; end if;
  select coalesce(nick, name) into nm from public.gft_emp where user_id = auth.uid();
  insert into public.kc_day (kitchen, day) values (p_kitchen, p_day) on conflict do nothing;
  update public.kc_day set
    data = case when p_val is null
      then data #- array[p_sheet, p_item, p_field]
      else jsonb_set(
             jsonb_set(case when data ? p_sheet then data else data || jsonb_build_object(p_sheet, '{}'::jsonb) end,
                       array[p_sheet, p_item], coalesce(data -> p_sheet -> p_item, '{}'::jsonb)),
             array[p_sheet, p_item, p_field], to_jsonb(p_val)) end,
    updated_at = now(),
    updated_by = coalesce(nm, case when boss then 'เจ้าของ' end)
  where kitchen = p_kitchen and day = p_day;
end $$;
revoke all on function public.kc_set(text,date,text,text,text,numeric) from public, anon;
grant execute on function public.kc_can(), public.kc_set(text,date,text,text,text,numeric) to authenticated;

-- หมายเหตุ (ข้อความ) ต่อรายการ และของทั้งวัน (key = 'day') · p_text ว่าง = ลบ
create or replace function public.kc_note(p_kitchen text, p_day date, p_key text, p_text text) returns void
language plpgsql volatile security definer set search_path = public as $$
declare nm text; boss boolean := public.is_owner(); today date := (now() at time zone 'Asia/Bangkok')::date; t text := nullif(btrim(coalesce(p_text,'')),'');
begin
  if p_kitchen not in ('fry','wok') then raise exception 'bad_kitchen'; end if;
  if not (boss or public.gft_can(case p_kitchen when 'wok' then 'wok' else 'kitchen' end,'count')) then raise exception 'not_allowed'; end if;
  if p_key is null or length(p_key) not between 1 and 80 then raise exception 'bad_item'; end if;
  if t is not null and length(t) > 400 then raise exception 'bad_val'; end if;
  if p_day > today or (not boss and p_day < today - 1) then raise exception 'bad_day'; end if;
  select coalesce(nick, name) into nm from public.gft_emp where user_id = auth.uid();
  insert into public.kc_day (kitchen, day) values (p_kitchen, p_day) on conflict do nothing;
  update public.kc_day set
    data = case when t is null
      then data #- array['notes', p_key]
      else jsonb_set(case when data ? 'notes' then data else data || jsonb_build_object('notes', '{}'::jsonb) end, array['notes', p_key], to_jsonb(t)) end,
    updated_at = now(),
    updated_by = coalesce(nm, case when boss then 'เจ้าของ' end)
  where kitchen = p_kitchen and day = p_day;
end $$;
revoke all on function public.kc_note(text,date,text,text) from public, anon;
grant execute on function public.kc_note(text,date,text,text) to authenticated;

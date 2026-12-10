-- แจ้งเตือนรายการจองโต๊ะรอตรวจ (เข้าเครื่องเจ้าของ/ผู้จัดการ)
-- ก่อนรัน: แทน __CRON_KEY__ ด้วยรหัสลับเดียวกับที่ตั้งใน secret CRON_KEY ของ function resv-push
create extension if not exists pg_net;
create extension if not exists pg_cron;

create table if not exists public.push_subs (
  endpoint text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  p256dh text not null,
  auth text not null,
  created_at timestamptz not null default now()
);
alter table public.push_subs enable row level security;
drop policy if exists push_subs_own on public.push_subs;
create policy push_subs_own on public.push_subs for all to authenticated
  using (user_id = auth.uid() and public.is_owner())
  with check (user_id = auth.uid() and public.is_owner());

create or replace function public.resv_push_trg() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.path like 'resv/%' and new.data->>'st' = 'pend'
     and (TG_OP = 'INSERT' or (old.data->>'st') is distinct from 'pend') then
    perform net.http_post(
      url := 'https://jjcpsanmkhgyeoxispio.supabase.co/functions/v1/resv-push',
      headers := '{"Content-Type":"application/json","x-cron-key":"__CRON_KEY__"}'::jsonb,
      body := jsonb_build_object('mode','new','path',new.path));
  end if;
  return new;
end $$;
drop trigger if exists resv_push on public.docs;
create trigger resv_push after insert or update on public.docs
  for each row execute function public.resv_push_trg();

select cron.unschedule(jobid) from cron.job where jobname = 'resv-wait-daily';
select cron.schedule('resv-wait-daily', '0 3,10 * * *', $$
  select net.http_post(
    url := 'https://jjcpsanmkhgyeoxispio.supabase.co/functions/v1/resv-push',
    headers := '{"Content-Type":"application/json","x-cron-key":"__CRON_KEY__"}'::jsonb,
    body := '{"mode":"daily"}'::jsonb) $$);   -- 10:00 และ 17:00 เวลาไทย

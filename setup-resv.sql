-- โต๊ะจอง: รูปแคปแชท + พนักงานจองแล้วต้องรอเจ้าของตรวจ (รันซ้ำได้)

-- 1) ที่เก็บรูปแคปแชท (ไม่เปิดสาธารณะ)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('resv', 'resv', false, 3145728, array['image/jpeg'])
on conflict (id) do update set public = false, file_size_limit = 3145728, allowed_mime_types = array['image/jpeg'];

drop policy if exists resv_img_read on storage.objects;
create policy resv_img_read on storage.objects for select to authenticated
  using (bucket_id = 'resv' and (public.is_owner() or public.gft_can('resv','book')));
drop policy if exists resv_img_add on storage.objects;
create policy resv_img_add on storage.objects for insert to authenticated
  with check (bucket_id = 'resv' and (public.is_owner() or public.gft_can('resv','book')));
drop policy if exists resv_img_del on storage.objects;
create policy resv_img_del on storage.objects for delete to authenticated
  using (bucket_id = 'resv' and (public.is_owner() or public.gft_can('resv','book')));

-- 2) ใครไม่ใช่เจ้าของ ลงหรือแก้การจองแล้ว จะกลับไป "รอตรวจ" เสมอ
create or replace function public.resv_force_pending() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.coll = 'resv' and not public.is_owner() then
    new.data := (coalesce(new.data, '{}'::jsonb) - 'okBy' - 'okAt' - 'backMsg') || jsonb_build_object('st', 'pend');
  end if;
  return new;
end $$;
drop trigger if exists resv_force_pending on public.docs;
create trigger resv_force_pending before insert or update on public.docs
  for each row when (new.coll = 'resv') execute function public.resv_force_pending();

-- =====================================================================
--  ตั้งรหัส 4 หลักของทุกคนเป็น 9119 (รันครั้งเดียวใน Supabase > SQL Editor)
--  - พนักงานระบบใหม่ (รหัสพนักงาน + PIN) และผู้จัดการ (ชื่อเล่น + PIN)
--  - พนักงานระบบเก่า (ชื่อ + PIN)
--  ไม่แตะ: รหัสกลางเจ้าของ (6 หลัก) · รหัสร้านบาร์ (6 หลัก) · อีเมล/รหัสผ่านยาว
--  รันซ้ำได้
-- =====================================================================
create extension if not exists pgcrypto with schema extensions;

-- พนักงาน + ผู้จัดการ (id >= 9000 คือผู้จัดการ)
update auth.users u
   set encrypted_password = extensions.crypt((case when e.id >= '9000' then 'mgr:' else 'emp:' end) || '9119:gft', extensions.gen_salt('bf'))
  from public.gft_emp e
 where e.user_id = u.id;

-- พนักงานระบบเก่า (ชื่อ + PIN)
update auth.users
   set encrypted_password = extensions.crypt('pin:9119:sahai', extensions.gen_salt('bf'))
 where email like '%@staff.example.com';

select (select count(*) from public.gft_emp) as emp_accounts,
       (select count(*) from auth.users where email like '%@staff.example.com') as legacy_accounts;

// ส่งแจ้งเตือนรายการจองโต๊ะที่รอตรวจ เข้าเครื่องเจ้าของ/ผู้จัดการที่กดเปิดแจ้งเตือนไว้
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";

Deno.serve(async (req) => {
  if (req.headers.get("x-cron-key") !== Deno.env.get("CRON_KEY")) return new Response("no", { status: 401 });
  const body = await req.json().catch(() => ({}));
  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  webpush.setVapidDetails("mailto:noreply@gft.example.com", Deno.env.get("VAPID_PUBLIC")!, Deno.env.get("VAPID_PRIVATE")!);

  const { data: docs } = await sb.from("docs").select("path,data").like("path", "resv/%");
  const pend = (docs || []).filter((d: any) => d.data && d.data.st === "pend");
  const age = (d: any) => (d.data.at ? (Date.now() - d.data.at) / 864e5 : 0);
  let title = "", text = "";
  if (body.mode === "new") {
    const d = pend.find((x: any) => x.path === body.path);
    if (!d) return new Response("skip");
    title = "มีรายการจองรอตรวจ";
    text = `${d.data.name || "ลูกค้า"} · ${d.data.people || "?"} คน · วันที่ ${d.data.date} (รอตรวจทั้งหมด ${pend.length})`;
  } else {
    const old = pend.filter((d: any) => age(d) >= 1), late = pend.filter((d: any) => age(d) >= 2);
    if (!old.length) return new Response("none");
    title = late.length ? `รอตรวจเกิน 2 วัน ${late.length} รายการ` : "รายการจองใกล้ครบ 2 วันที่ยังไม่ได้ตรวจ";
    text = `รอตรวจทั้งหมด ${pend.length} รายการ` + (late.length ? ` · เกิน 2 วัน ${late.length}` : ` · ใกล้ครบ 2 วัน ${old.length}`) + " แตะเพื่อเปิดตรวจ";
  }
  const { data: subs } = await sb.from("push_subs").select("endpoint,p256dh,auth");
  let sent = 0;
  for (const s of subs || []) {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
        JSON.stringify({ title, body: text, url: "./?go=resv" }), { TTL: 86400 });
      sent++;
    } catch (e: any) {
      if (e && (e.statusCode === 404 || e.statusCode === 410)) await sb.from("push_subs").delete().eq("endpoint", s.endpoint);
    }
  }
  return new Response("sent " + sent);
});

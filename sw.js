/* สมุดจ่ายรายวัน · service worker: เปิดหน้าแอปได้แม้ไม่มีอินเทอร์เน็ต (ข้อมูลต้องใช้เน็ตเหมือนเดิม) */
const V = "gft-v13";
const SHELL = ["./", "index.html", "bar/", "kitchen/", "wok/", "manifest.webmanifest", "icon-192.png", "icon-512.png", "icon-maskable-512.png", "apple-touch-icon.png", "logo.jpg", "logo.png", "mark.png"];
const EXT = [
  "https://cdnjs.cloudflare.com/ajax/libs/qrcode-generator/1.4.4/qrcode.min.js",
  "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.119.2/dist/umd/supabase.js",
  "https://fonts.googleapis.com/css2?family=IBM+Plex+Sans+Thai:wght@400;500;600;700&display=swap"
];
const pageKey = u => new URL(u.pathname.endsWith("/") ? u.pathname : u.pathname.replace(/[^/]*$/, ""), u.origin).href;   // เก็บหน้าแอปแยกตามโฟลเดอร์ (หน้าหลัก / หน้าบาร์)
self.addEventListener("install", e => {
  e.waitUntil((async () => {
    const c = await caches.open(V);
    await Promise.all(SHELL.map(u => c.add(u).catch(() => {})));
    await Promise.all(EXT.map(u => fetch(u, { mode: "no-cors" }).then(r => c.put(u, r)).catch(() => {})));
    await self.skipWaiting();
  })());
});
self.addEventListener("activate", e => {
  e.waitUntil((async () => {
    for (const k of await caches.keys()) if (k !== V) await caches.delete(k);
    await self.clients.claim();
  })());
});
self.addEventListener("fetch", e => {
  const req = e.request;
  if (req.method !== "GET") return;
  const url = new URL(req.url);
  if (url.hostname.endsWith("supabase.co")) return;          // ข้อมูลจริงไม่เก็บแคช
  if (req.mode === "navigate") {                              // หน้าแอป: เอาของใหม่จากเน็ตก่อน ถ้าไม่มีเน็ตใช้ที่เก็บไว้
    e.respondWith((async () => {
      try {
        const r = await Promise.race([fetch(req), new Promise((_, rej) => setTimeout(() => rej(new Error("slow")), 6000))]);
        const c = await caches.open(V); if (r.ok) c.put(pageKey(url), r.clone()); return r;
      } catch (err) {
        const hit = await caches.match(pageKey(url), { ignoreSearch: true });
        if (hit || /\/(bar|kitchen|wok)\//.test(url.pathname)) return hit || Response.error();
        return (await caches.match("index.html", { ignoreSearch: true })) || (await caches.match("./", { ignoreSearch: true })) || Response.error();
      }
    })());
    return;
  }
  e.respondWith((async () => {                                // ไฟล์อื่น: ใช้ที่เก็บไว้ก่อน แล้วอัปเดตเบื้องหลัง
    const c = await caches.open(V);
    const hit = await c.match(req, { ignoreSearch: url.origin === location.origin });
    const net = fetch(req).then(r => { if (r && (r.ok || r.type === "opaque")) c.put(req, r.clone()); return r; }).catch(() => null);
    return hit || (await net) || Response.error();
  })());
});

/* แจ้งเตือนจากเซิร์ฟเวอร์ (รายการจองรอตรวจ) */
self.addEventListener("push", e => {
  let d = {}; try { d = e.data ? e.data.json() : {}; } catch (err) {}
  e.waitUntil(self.registration.showNotification(d.title || "มีรายการรอตรวจ", {
    body: d.body || "", icon: "icon-192.png", badge: "icon-192.png", tag: "resv-wait", renotify: true, data: { url: d.url || "./?go=resv" }
  }));
});
self.addEventListener("notificationclick", e => {
  e.notification.close();
  const url = new URL((e.notification.data && e.notification.data.url) || "./?go=resv", self.registration.scope).href;
  e.waitUntil((async () => {
    const cs = await clients.matchAll({ type: "window", includeUncontrolled: true });
    for (const c of cs) { if ("focus" in c) { try { await c.navigate(url); } catch (err) {} return c.focus(); } }
    return clients.openWindow(url);
  })());
});

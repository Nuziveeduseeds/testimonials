// Offline app shell: the app opens with no signal; videos queue in the app and upload later.
// Network first (so updates arrive), but never wait more than 4 s on a weak signal: the saved copy is used instead.
const CACHE = 'nsl-pilot-v20';
const SHELL = ['./', './index.html', './config.js', './manifest.webmanifest', './icon-192.png', './icon-512.png'];

self.addEventListener('install', (e) => e.waitUntil((async () => {
  const c = await caches.open(CACHE);
  // one missing file must not stop the rest from being saved
  await Promise.all(SHELL.map((u) => fetch(u, { cache: 'reload' }).then((r) => r.ok && c.put(u, r)).catch(() => {})));
  await self.skipWaiting();
})()));

self.addEventListener('activate', (e) => e.waitUntil((async () => {
  for (const k of await caches.keys()) if (k !== CACHE) await caches.delete(k);
  await self.clients.claim();
})()));

const timeout = (ms) => new Promise((r) => setTimeout(() => r(null), ms));

self.addEventListener('fetch', (e) => {
  const req = e.request, u = new URL(req.url);
  if (req.method !== 'GET' || u.origin !== location.origin) return; // Supabase and fonts go straight to the network
  const isPage = req.mode === 'navigate' || /\/(index\.html)?$/.test(u.pathname);
  e.respondWith((async () => {
    const c = await caches.open(CACHE);
    const net = fetch(req, { cache: 'no-cache' }).then(async (r) => {
      if (r && r.ok) { await c.put(isPage ? './index.html' : req, r.clone()); if (isPage) await c.put('./', r.clone()); }
      return r;
    }).catch(() => null);
    const first = await Promise.race([net, timeout(4000)]);
    if (first && first.ok) return first;
    const saved = isPage ? (await c.match('./index.html')) || (await c.match('./')) : await c.match(req, { ignoreSearch: true });
    if (saved) return saved;
    return (await net) || new Response('Offline', { status: 503, headers: { 'Content-Type': 'text/plain' } });
  })());
});

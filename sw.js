/* ZouChat service worker : ouverture instantanée et mode hors ligne.
   - Coquille de l'app : affichée tout de suite depuis le cache, mise à jour en arrière-plan.
   - Bibliothèque Supabase : mise en cache pour ne plus dépendre du CDN.
   - Les appels API (messages, auth, appels) ne passent JAMAIS par le cache. */
const SHELL = 'zc-shell-v1', LIB = 'zc-lib-v1', IMG = 'zc-img-v1';
const SCOPE = self.registration.scope;
const PRECACHE = [SCOPE, SCOPE + 'manifest.webmanifest', SCOPE + 'icon-192.png', SCOPE + 'icon-512.png', SCOPE + 'apple-touch-icon.png'];

const LIB_URL = 'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2';
self.addEventListener('install', event => {
  event.waitUntil(Promise.all([
    caches.open(SHELL).then(c => Promise.all(PRECACHE.map(u => c.add(new Request(u, { cache: 'reload' })).catch(() => {})))),
    caches.open(LIB).then(c => c.match(LIB_URL).then(hit => hit || c.add(LIB_URL)).catch(() => {}))
  ]).then(() => self.skipWaiting()));
});
self.addEventListener('activate', event => {
  event.waitUntil(caches.keys().then(keys => Promise.all(keys.filter(k => ![SHELL, LIB, IMG].includes(k)).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});

async function swr(cacheName, key, request, opts = {}) {
  const cache = await caches.open(cacheName);
  const cached = await cache.match(key);
  const refresh = fetch(request).then(res => {
    if (res && (res.ok || res.type === 'opaque')) cache.put(key, res.clone());
    return res;
  });
  if (cached && !opts.forceNetwork) { refresh.catch(() => {}); return cached; }
  try { return await refresh; } catch (e) { if (cached) return cached; throw e; }
}

self.addEventListener('fetch', event => {
  const req = event.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);

  if (url.origin === self.location.origin) {
    if (url.pathname.endsWith('/version.json') || url.pathname.endsWith('/sw.js')) return; // toujours le réseau
    const isPage = req.mode === 'navigate' || url.pathname.endsWith('/') || url.pathname.endsWith('/index.html');
    if (isPage) {
      const fresh = req.cache === 'reload' || req.cache === 'no-store';
      event.respondWith(swr(SHELL, SCOPE, new Request(SCOPE, { cache: 'no-cache' }), { forceNetwork: fresh })
        .catch(() => new Response('<meta charset="utf-8"><body style="font:16px system-ui;padding:32px"><h2>ZouChat</h2><p>Hors ligne. Reconnecte-toi une première fois à internet pour activer le mode hors ligne.</p>', { headers: { 'Content-Type': 'text/html; charset=utf-8' } })));
      return;
    }
    event.respondWith(swr(SHELL, req, req));
    return;
  }
  if (url.hostname === 'cdn.jsdelivr.net' && url.pathname.includes('/@supabase/')) {
    event.respondWith(swr(LIB, req.url, req));
    return;
  }
  if (url.pathname.includes('/storage/v1/object/public/zouchat-avatars/')) {
    event.respondWith(swr(IMG, req.url, req).then(async res => {
      const c = await caches.open(IMG); const keys = await c.keys();
      if (keys.length > 150) await Promise.all(keys.slice(0, keys.length - 150).map(k => c.delete(k)));
      return res;
    }).catch(() => Response.error()));
  }
});

/* Notifications poussées (iPhone installé sur l'écran d'accueil, navigateurs) */
self.addEventListener('push', event => {
  let d = {};
  try { d = event.data ? event.data.json() : {}; } catch (e) {}
  const title = d.title || 'ZouChat';
  event.waitUntil(self.registration.showNotification(title, {
    body: d.body || 'Tu as reçu un nouveau message.',
    icon: SCOPE + 'icon-192.png',
    badge: SCOPE + 'icon-192.png',
    tag: d.tag || 'zouchat',
    renotify: true,
    data: { conversation_id: d.conversation_id || null }
  }));
});
self.addEventListener('notificationclick', event => {
  event.notification.close();
  const conv = event.notification.data && event.notification.data.conversation_id;
  event.waitUntil((async () => {
    const list = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    for (const c of list) {
      if (c.url.startsWith(SCOPE)) { await c.focus(); if (conv) c.postMessage({ type: 'zc-open', conversation_id: conv }); return; }
    }
    await self.clients.openWindow(SCOPE + (conv ? '?open=' + encodeURIComponent(conv) : ''));
  })());
});

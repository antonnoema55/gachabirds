/* GachaBirds · service worker: la app se abre rápido y las fotos, siluetas y cantos
   se guardan en el móvil después de verlos una vez. Los datos de la partida siempre
   se piden al servidor. */
const VERSION = 'gb-v1';
const BASICO = ['./', 'index.html', 'juego.js', 'config.js', 'vendor/supabase.js', 'cartas.json', 'manifest.webmanifest', 'iconos/icon-192.png'];
self.addEventListener('install', e => {
  e.waitUntil(caches.open(VERSION).then(c => c.addAll(BASICO)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== VERSION).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', e => {
  const url = new URL(e.request.url);
  if (e.request.method !== 'GET' || url.origin !== location.origin) return;
  if (/\/(img|siluetas|cantos)\//.test(url.pathname)) {
    // fotos, siluetas y cantos: primero lo guardado
    e.respondWith(caches.open(VERSION).then(async c => {
      const r = await c.match(e.request);
      if (r) return r;
      const n = await fetch(e.request);
      if (n.ok && n.status === 200) c.put(e.request, n.clone());
      return n;
    }));
    return;
  }
  // resto (código y cartas): primero la red, para tener siempre la última versión
  e.respondWith(fetch(e.request).then(n => {
    if (n.ok) caches.open(VERSION).then(c => c.put(e.request, n.clone()));
    return n;
  }).catch(() => caches.match(e.request)));
});

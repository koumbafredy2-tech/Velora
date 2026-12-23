// Service worker VELORA : permet l'installation comme une appli.
// Réseau d'abord (toujours la dernière version), copie de secours hors connexion.
const CACHE = 'velora-v1';
const BASE = ['/', '/manifest.webmanifest', '/icones/icone-192.png', '/icones/icone-512.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => c.addAll(BASE)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', e => {
  e.waitUntil(
    caches.keys()
      .then(keys => Promise.all(keys.filter(k => k !== CACHE).map(k => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', e => {
  const req = e.request;
  const url = new URL(req.url);
  // Seulement les pages et fichiers du site lui-même (jamais Supabase ni WhatsApp).
  if (req.method !== 'GET' || url.origin !== location.origin) return;
  // La vidéo tuto va droit au réseau : jamais gardée sur le téléphone, lecture par morceaux intacte.
  if (url.pathname.startsWith('/video/')) return;
  e.respondWith(
    fetch(req).then(res => {
      if (res.ok && (req.mode === 'navigate' || url.pathname.startsWith('/icones/'))) {
        const copie = res.clone();
        caches.open(CACHE).then(c => c.put(req.mode === 'navigate' ? '/' : req, copie));
      }
      return res;
    }).catch(() => caches.match(req).then(r => r || caches.match('/')))
  );
});

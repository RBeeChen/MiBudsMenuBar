/**
 * Offline-first Service Worker for GitHub Pages PWA.
 * Pre-caches every static file in the web app so it works completely offline
 * after being added to the home screen.
 */

const CACHE_NAME = "mibuds-web-v5";
const PRECACHE_ASSETS = [
  "./",
  "./index.html",
  "./manifest.webmanifest",
  "./assets/icon.svg",
  "./assets/icon-192.png",
  "./assets/icon-512.png",
  "./data/device_catalog.json",
  "./styles/tokens.css",
  "./styles/themes.css",
  "./styles/app.css",
  "./js/app.js",
  "./js/protocol/safer-plus.js",
  "./js/protocol/rcsp.js",
  "./js/protocol/transport.js",
  "./js/protocol/auth-command.js",
  "./js/protocol/auth-raw.js",
  "./js/protocol/battery.js",
  "./js/protocol/noise.js",
  "./js/protocol/gestures.js",
  "./js/catalog/catalog.js",
  "./js/catalog/capabilities.js",
  "./js/transport/web-serial.js",
  "./js/transport/web-bluetooth.js",
  "./js/transport/demo-device.js",
  "./js/ui/icons.js",
  "./js/ui/theme.js",
  "./js/ui/storage.js",
  "./js/ui/renderer.js",
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches
      .open(CACHE_NAME)
      .then((cache) => cache.addAll(PRECACHE_ASSETS))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE_NAME).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const req = event.request;
  if (req.method !== "GET") return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;

  event.respondWith(
    caches.match(req).then((cached) => {
      if (cached) return cached;
      return fetch(req)
        .then((res) => {
          if (res && res.ok) {
            const copy = res.clone();
            caches.open(CACHE_NAME).then((cache) => cache.put(req, copy));
          }
          return res;
        })
        .catch(() => caches.match("./index.html"));
    })
  );
});

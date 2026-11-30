const neutral = '%%neutralHosts%%'.split(',').includes(new URL(self.location.origin).hostname);
const CACHE_NAME = neutral ? 'hafa-class-shell-v1' : 'csg-learn-shell-v4';
const RUNTIME_CACHE = neutral ? 'hafa-class-runtime-v1' : 'csg-learn-runtime-v4';
const OFFLINE_URL = neutral ? '/hafa-class/offline.html' : '/offline.html';
const MANIFEST_URL = neutral ? '/hafa-class/manifest.json' : '/manifest.json';
const PUSH_NAME = neutral ? 'Hafa Class' : '%%productName%%';
const PUSH_ICON = neutral ? '/hafa-class/icon-192-PLACEHOLDER.png' : '/icon-192x192.png';
const PUSH_BADGE = neutral ? '/hafa-class/icon-180-PLACEHOLDER.png' : '/icon-180x180.png';
const APP_SHELL_ASSETS = [
  OFFLINE_URL,
  MANIFEST_URL,
  PUSH_ICON,
  ...(neutral
    ? [PUSH_BADGE, '/hafa-class/icon-512-PLACEHOLDER.png']
    : ['/icon-512x512.png', '/favicon-32x32.png']),
];

async function safeCachePut(cacheName, request, response) {
  if (!response || !response.ok) return;

  try {
    const cache = await caches.open(cacheName);
    await cache.put(request, response);
  } catch (error) {
    console.warn('[sw] Cache write skipped', error);
  }
}

function offlineAssetResponse() {
  return new Response('', {
    status: 503,
    statusText: 'Offline',
  });
}

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME).then((cache) => cache.addAll(APP_SHELL_ASSETS))
  );
  self.skipWaiting();
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys().then((keys) =>
      Promise.all(keys.filter((key) => key !== CACHE_NAME && key !== RUNTIME_CACHE).map((key) => caches.delete(key)))
    )
  );
  self.clients.claim();
});

self.addEventListener('fetch', (event) => {
  if (event.request.method !== 'GET') return;

  const requestUrl = new URL(event.request.url);
  const sameOrigin = requestUrl.origin === self.location.origin;

  if (event.request.mode === 'navigate') {
    event.respondWith(
      fetch(event.request)
        .then((response) => {
          const copy = response.clone();
          event.waitUntil(safeCachePut(RUNTIME_CACHE, event.request, copy));
          return response;
        })
        .catch(async () => {
          const cachedPage = await caches.match(event.request);
          return cachedPage || caches.match(OFFLINE_URL);
        })
    );
    return;
  }

  if (!sameOrigin) return;

  const isStaticAsset =
    requestUrl.pathname.startsWith('/assets/') ||
    requestUrl.pathname === MANIFEST_URL ||
    requestUrl.pathname.endsWith('.png') ||
    requestUrl.pathname.endsWith('.ico') ||
    requestUrl.pathname.endsWith('.css') ||
    requestUrl.pathname.endsWith('.js');

  if (isStaticAsset) {
    event.respondWith(
      fetch(event.request, { cache: 'no-cache' })
        .then((response) => {
          const copy = response.clone();
          event.waitUntil(safeCachePut(RUNTIME_CACHE, event.request, copy));
          return response;
        })
        .catch(async (error) => {
          console.warn('[sw] Static asset fetch failed', event.request.url, error);
          return await caches.match(event.request) || offlineAssetResponse();
        })
    );
  }
});

function notificationTargetPath(data) {
  data.path = data.destination_path || data.path;
  const path = typeof data.path === 'string' && data.path.startsWith('/') && !data.path.startsWith('//') ? data.path : '/';
  const messageId = String(data.message_id ?? '');
  if (/^\/messages\/(?:dm\/)?[1-9]\d*$/.test(path) && /^[1-9]\d*$/.test(messageId)) {
    return `${path}?message_id=${messageId}`;
  }
  return path;
}

self.addEventListener('push', (event) => {
  let data = {};
  if (event.data) {
    try {
      data = event.data.json();
    } catch {
      data = { title: PUSH_NAME, body: event.data.text() };
    }
  }

  const title = data.title || PUSH_NAME;
  const slug = typeof data.school_slug === 'string' && /^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(data.school_slug) ? data.school_slug : null;
  const icon = slug && typeof data.icon === 'string' && /^(?:https:\/\/|\/[a-z0-9._-])/i.test(data.icon) ? data.icon : PUSH_ICON;
  const options = {
    body: data.body || 'You have a new update.',
    icon,
    badge: PUSH_BADGE,
    tag: slug ? `${slug}:${data.tag || 'school-update'}` : (data.tag || 'csg-learning-update'),
    data: {
      path: notificationTargetPath(data),
      ...(slug ? { school_slug: slug } : {}),
    },
  };

  event.waitUntil(self.registration.showNotification(title, options));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const path = event.notification.data?.path || '/';
  const target = new URL(path, self.location.origin);
  if (target.origin !== self.location.origin) return;
  const slug = event.notification.data?.school_slug;
  if (typeof slug === 'string' && /^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(slug)) {
    target.searchParams.set('school_slug', slug);
    // Start the school bootstrap in its own tab, keeping any open draft intact.
    event.waitUntil(self.clients.openWindow(target.href));
    return;
  }
  const targetUrl = target.href;

  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((clients) => {
      for (const client of clients) {
        if (client.url === targetUrl && 'focus' in client) {
          return client.focus();
        }
        const openUrl = new URL(client.url);
        if (openUrl.origin === self.location.origin && openUrl.pathname === new URL(targetUrl).pathname && 'navigate' in client) {
          return client.navigate(targetUrl)
            .then((navigated) => navigated ? navigated.focus() : self.clients.openWindow(targetUrl))
            .catch(() => self.clients.openWindow(targetUrl));
        }
      }
      return self.clients.openWindow(targetUrl);
    })
  );
});

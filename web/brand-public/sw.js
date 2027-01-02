const neutral = '%%neutralHosts%%'.split(',').includes(new URL(self.location.origin).hostname);
const CACHE_NAME = neutral ? 'hafa-class-shell-v1' : 'csg-learn-shell-v4';
const RUNTIME_CACHE = neutral ? 'hafa-class-runtime-v1' : 'csg-learn-runtime-v4';
const OFFLINE_URL = neutral ? '/hafa-class/offline.html' : '/offline.html';
const MANIFEST_URL = neutral ? '/hafa-class/manifest.json' : '/manifest.json';
const PUSH_NAME = neutral ? '%%platformName%%' : '%%productName%%';
const PUSH_ICON = neutral ? '/hafa-class/icon-192x192.png' : '/icon-192x192.png';
const PUSH_BADGE = neutral ? '/hafa-class/icon-180x180.png' : '/icon-180x180.png';
const APP_SHELL_ASSETS = [
  OFFLINE_URL,
  MANIFEST_URL,
  PUSH_ICON,
  ...(neutral
    ? [PUSH_BADGE, '/hafa-class/icon-512x512.png']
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

  if (/^\/watch(?:\.html|\/)?$/.test(requestUrl.pathname)) return;

  if (event.request.mode === 'navigate') {
    // A Get a hint hand-off page names a lesson and block; it isn't kept offline.
    const hintHandoff = ['/hint-handoff', '/hint-handoff/'].includes(requestUrl.pathname.toLowerCase());
    event.respondWith(
      fetch(event.request)
        .then((response) => {
          if (!hintHandoff) {
            const copy = response.clone();
            event.waitUntil(safeCachePut(RUNTIME_CACHE, event.request, copy));
          }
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
    // CSG keeps replacing notifications posted before school activation.
    tag: slug && slug !== 'csg' ? `${slug}:${data.tag || 'school-update'}` : (data.tag || 'csg-learning-update'),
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
  const scoped = typeof slug === 'string' && /^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(slug);
  if (scoped) target.searchParams.set('school_slug', slug);
  const targetUrl = target.href;

  const navigateClient = (client) => client.navigate(targetUrl)
    .then((navigated) => navigated ? navigated.focus() : self.clients.openWindow(targetUrl))
    .catch(() => self.clients.openWindow(targetUrl));

  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((clients) => {
      if (scoped) {
        const exact = clients.find((client) => client.url === targetUrl && 'focus' in client);
        if (exact) return exact.focus();
        const sameOrigin = clients.filter((client) => new URL(client.url).origin === target.origin && 'navigate' in client);
        const existing = sameOrigin.find((client) => new URL(client.url).pathname === target.pathname) || sameOrigin[0];
        return existing ? navigateClient(existing) : self.clients.openWindow(targetUrl);
      }
      for (const client of clients) {
        if (client.url === targetUrl && 'focus' in client) {
          return client.focus();
        }
        const openUrl = new URL(client.url);
        if (openUrl.origin === self.location.origin && openUrl.pathname === new URL(targetUrl).pathname && 'navigate' in client) {
          return navigateClient(client);
        }
      }
      return self.clients.openWindow(targetUrl);
    })
  );
});

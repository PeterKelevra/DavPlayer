/* Service worker de DavPlayer. Plantilla: vite.config.ts pone la versión y la lista de ficheros en la build.
 *
 * - La app (HTML, JS, CSS, iconos, fragmentos de libmedia) se guarda al instalar: abre sin conexión.
 * - Los decodificadores WASM de libmedia (cdn.jsdelivr.net) y las carátulas se guardan la primera
 *   vez que se usan y después se sirven desde la caché (también sin conexión).
 * - El resto (proxy WebDAV, Cinemeta, subtítulos) va siempre a la red: nunca se intercepta el vídeo.
 */
const VERSION = __VERSION__
const PRECACHE = __PRECACHE__
const APP_CACHE = `app-${VERSION}`
const WASM_CACHE = 'libmedia-wasm-v1'
const IMAGE_CACHE = 'images-v1'
const MAX_IMAGES = 1500

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches
      .open(APP_CACHE)
      .then((c) => c.addAll(PRECACHE.map((f) => new Request(f, { cache: 'reload' }))))
      .then(() => self.skipWaiting()),
  )
})

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) => Promise.all(keys.filter((k) => k.startsWith('app-') && k !== APP_CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim()),
  )
})

const isWasm = (url) => url.hostname === 'cdn.jsdelivr.net' && url.pathname.includes('/libmedia@')

async function cacheFirst(cacheName, request, { trim } = {}) {
  const cache = await caches.open(cacheName)
  const hit = await cache.match(request, { ignoreVary: true })
  if (hit) return hit
  const res = await fetch(request)
  if (res.ok || res.type === 'opaque') {
    cache.put(request, res.clone()).then(() => (trim ? trimCache(cache, trim) : undefined)).catch(() => {})
  }
  return res
}

async function trimCache(cache, max) {
  const keys = await cache.keys()
  for (let i = 0; i < keys.length - max; i++) await cache.delete(keys[i])
}

self.addEventListener('fetch', (event) => {
  const req = event.request
  if (req.method !== 'GET' || req.headers.has('range')) return
  const url = new URL(req.url)

  // Navegación: red primero (para recibir versiones nuevas) y, sin conexión, la app guardada
  if (req.mode === 'navigate') {
    event.respondWith(
      fetch(req).catch(async () => (await caches.match(req, { ignoreSearch: true })) ?? (await caches.match('./')) ?? Response.error()),
    )
    return
  }
  if (url.origin === self.location.origin) {
    event.respondWith(caches.match(req, { ignoreSearch: true }).then((hit) => hit ?? fetch(req)))
    return
  }
  if (isWasm(url)) {
    event.respondWith(cacheFirst(WASM_CACHE, req))
    return
  }
  if (req.destination === 'image') {
    event.respondWith(cacheFirst(IMAGE_CACHE, req, { trim: MAX_IMAGES }).catch(() => Response.error()))
  }
})

// La app pide guardar por adelantado los decodificadores más comunes (antes de la primera descarga)
self.addEventListener('message', (event) => {
  if (event.data?.type !== 'precache-wasm') return
  event.waitUntil(
    caches.open(WASM_CACHE).then((cache) =>
      Promise.all(
        event.data.urls.map(async (u) => {
          if (await cache.match(u)) return
          const res = await fetch(u).catch(() => null)
          if (res?.ok) await cache.put(u, res)
        }),
      ),
    ),
  )
})

// Al tocar el aviso de una descarga: se abre (o se enfoca) la app en Descargas
self.addEventListener('notificationclick', (event) => {
  event.notification.close()
  const url = new URL(event.notification.data?.url ?? './', self.registration.scope).href
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((list) => {
      const client = list[0]
      if (client) return client.navigate(url).then((c) => (c ?? client).focus())
      return self.clients.openWindow(url)
    }),
  )
})

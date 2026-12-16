import { execSync } from 'node:child_process'
import { readFileSync, readdirSync, statSync } from 'node:fs'
import { join, relative } from 'node:path'
import { Readable } from 'node:stream'
import { defineConfig, type Plugin } from 'vite'
import react from '@vitejs/plugin-react'
import tailwindcss from '@tailwindcss/vite'

// Versión de la build: commit corto y fecha, para saber qué se está cargando (p. ej. en el iPhone)
function gitHash(): string {
  try {
    return execSync('git rev-parse --short HEAD').toString().trim()
  } catch {
    return 'sin git'
  }
}
const BUILD_INFO = `${gitHash()} · ${new Date().toISOString().slice(0, 16).replace('T', ' ')} UTC`

function listFiles(dir: string): string[] {
  return readdirSync(dir).flatMap((f) => {
    const p = join(dir, f)
    return statSync(p).isDirectory() ? listFiles(p) : [p]
  })
}

/**
 * Genera sw.js (service worker) en la build, con la lista de ficheros de la app para que
 * se abra sin conexión. La plantilla está en sw/sw.js.
 */
function serviceWorker(): Plugin {
  return {
    name: 'davplayer-sw',
    apply: 'build',
    generateBundle(_, bundle) {
      const publicFiles = listFiles('public').map((f) => relative('public', f).split('\\').join('/'))
      const files = ['./', ...Object.keys(bundle), ...publicFiles].filter((f) => !f.endsWith('.map') && f !== 'sw.js')
      const source = readFileSync('sw/sw.js', 'utf8')
        .replace('__VERSION__', JSON.stringify(BUILD_INFO))
        .replace('__PRECACHE__', JSON.stringify(files, null, 1))
      this.emitFile({ type: 'asset', fileName: 'sw.js', source })
    },
  }
}

/**
 * Solo en desarrollo: /dav?u=<url> lo reenvía el propio servidor de Vite al WebDAV. Como la app
 * llama a su mismo origen no hay CORS, así que `npm run dev` funciona sin desplegar el proxy.
 * En producción esa ruta la da el worker rd-proxy (real-debrid-media-manager/worker).
 */
function devDavProxy(): Plugin {
  return {
    name: 'davplayer-dev-dav-proxy',
    apply: 'serve',
    configureServer(server) {
      server.middlewares.use('/dav', async (req, res) => {
        try {
          const target = new URL(new URL(req.url ?? '', 'http://x').searchParams.get('u') ?? '')
          const headers: Record<string, string> = { 'accept-encoding': 'identity' }
          for (const h of ['authorization', 'depth', 'range', 'content-type']) {
            const v = req.headers[h]
            if (typeof v === 'string') headers[h] = v
          }
          const body = req.method === 'PROPFIND' ? Buffer.concat(await req.toArray()) : undefined
          // Redirecciones a mano: la contraseña solo va al host original (no al servidor de descarga)
          let url = target.toString()
          let up: Response
          for (let i = 0; ; i++) {
            const h = { ...headers }
            if (new URL(url).host !== target.host) delete h.authorization
            up = await fetch(url, { method: req.method, headers: h, body, redirect: 'manual' })
            const loc = up.headers.get('location')
            if (i >= 5 || ![301, 302, 303, 307, 308].includes(up.status) || !loc) break
            await up.body?.cancel()
            url = new URL(loc, url).toString()
          }
          const out: Record<string, string> = {}
          for (const h of ['content-type', 'content-length', 'content-range', 'accept-ranges', 'last-modified', 'etag']) {
            const v = up.headers.get(h)
            if (v) out[h] = v
          }
          res.writeHead(up.status, out)
          if (up.body) Readable.fromWeb(up.body as never).on('error', () => res.destroy()).pipe(res)
          else res.end()
        } catch (e) {
          res.statusCode = 502
          res.end(String(e))
        }
      })
    },
  }
}

export default defineConfig({
  base: './',
  define: { __BUILD_INFO__: JSON.stringify(BUILD_INFO) },
  plugins: [react(), tailwindcss(), serviceWorker(), devDavProxy()],
  // libmedia carga sus fragmentos (chunks) en diferido: no debe pre-empaquetarse o esos chunks dan 404
  optimizeDeps: { exclude: ['@libmedia/avplayer'] },
  worker: { format: 'es' },
})

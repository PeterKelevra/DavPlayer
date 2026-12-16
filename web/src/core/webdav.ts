// Cliente WebDAV mínimo: PROPFIND (Depth 1) y construcción de URLs.
// Port de Packages/DavCore/Sources/DavCore/WebDAVClient.swift.
//
// El navegador aplica CORS: casi ningún WebDAV (Real-Debrid incluido) lo permite, así que las
// peticiones pasan por el proxy (rd-proxy, ruta /dav) cuando está configurado: `${proxy}/dav?u=<url>`.
import { isSample } from './filenameParser.ts'
import { isVideo, type DAVItem, type MediaFile, type ServerConfig } from './models.ts'

export class WebDAVError extends Error {
  readonly status?: number
  constructor(message: string, status?: number) {
    super(message)
    this.status = status
  }
}

/** Codifica una ruta para la URL (los separadores "/" se mantienen). */
export function encodePath(path: string): string {
  return path
    .split('/')
    .map((seg) => encodeURIComponent(seg).replace(/%(21|24|26|27|28|29|2A|2B|2C|3B|3D|3A|40)/g, (_, h: string) => String.fromCharCode(parseInt(h, 16))))
    .join('/')
}

function safeDecode(s: string): string {
  try {
    return decodeURIComponent(s)
  } catch {
    return s
  }
}

/** URL de un fichero: base + ruta (si la ruta ya incluye la ruta de la base, no se duplica). */
export function davURL(base: string, path: string): string {
  const u = new URL(base)
  const basePath = safeDecode(u.pathname.endsWith('/') ? u.pathname.slice(0, -1) : u.pathname)
  const rel = path.startsWith('/') ? path : '/' + path
  const full = !basePath || rel.startsWith(basePath + '/') ? rel : basePath + rel
  return `${u.protocol}//${u.host}${encodePath(full)}`
}

export function normalizePath(path: string): string {
  let p = safeDecode(path)
  while (p.endsWith('/') && p.length > 1) p = p.slice(0, -1)
  return p
}

const PROPFIND_BODY = `<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:"><d:prop>
<d:resourcetype/><d:getcontentlength/><d:getlastmodified/><d:getcontenttype/>
</d:prop></d:propfind>`

export class WebDAVClient {
  readonly config: ServerConfig
  private readonly password: string
  /** Proxy CORS (URL del worker) o vacío para ir directo al servidor. */
  private readonly proxy: string

  constructor(config: ServerConfig, password: string, proxy = '') {
    this.config = config
    this.password = password
    this.proxy = proxy.replace(/\/+$/, '')
  }

  get authorizationHeader(): string {
    const bytes = new TextEncoder().encode(`${this.config.username}:${this.password}`)
    let bin = ''
    for (const b of bytes) bin += String.fromCharCode(b)
    return `Basic ${btoa(bin)}`
  }

  /** URL de un fichero en el servidor (sin credenciales). */
  url(path: string): string {
    return davURL(this.config.baseURL, path)
  }

  /** URL con credenciales embebidas (user:pass@host) para reproductores externos (VLC). */
  authenticatedURL(path: string): string {
    const u = new URL(this.url(path))
    return `${u.protocol}//${encodeURIComponent(this.config.username)}:${encodeURIComponent(this.password)}@${u.host}${u.pathname}`
  }

  /** URL a la que hace la petición el navegador: la del proxy, si lo hay. */
  requestURL(path: string): string {
    const target = this.url(path)
    return this.proxy ? `${this.proxy}/dav?u=${encodeURIComponent(target)}` : target
  }

  async list(path: string): Promise<DAVItem[]> {
    let dirPath = path.endsWith('/') ? path : path + '/'
    if (!dirPath.startsWith('/')) dirPath = '/' + dirPath
    let res: Response
    try {
      res = await fetch(this.requestURL(dirPath), {
        method: 'PROPFIND',
        headers: {
          Depth: '1',
          Authorization: this.authorizationHeader,
          'Content-Type': 'application/xml; charset=utf-8',
        },
        body: PROPFIND_BODY,
      })
    } catch {
      throw new WebDAVError(
        this.proxy
          ? 'No se pudo conectar con el proxy. Revisa la URL del proxy en Ajustes.'
          : 'No se pudo conectar. El navegador bloquea la petición (CORS): configura el proxy en Ajustes.',
      )
    }
    if (res.status === 403 && this.proxy) {
      // El proxy rechaza el origen o el host con un 403 y un texto propio
      const text = (await res.text().catch(() => '')).trim()
      if (/not allowed/i.test(text)) throw new WebDAVError(`El proxy rechaza la petición (${text}). Revisa su configuración.`, 403)
    }
    if (res.status === 401 || res.status === 403) throw new WebDAVError('Usuario o contraseña WebDAV incorrectos', res.status)
    if (res.status !== 207 && res.status !== 200) throw new WebDAVError(`El servidor WebDAV respondió con el código ${res.status}`, res.status)
    const items = parsePropfind(await res.text())
    const selfPath = normalizePath(new URL(this.url(dirPath)).pathname)
    return items.filter((i) => normalizePath(i.path) !== selfPath)
  }

  /** Recorre recursivamente las carpetas y devuelve los ficheros de vídeo. */
  async scanVideos(roots: string[], maxConcurrent = 6, progress?: (folders: number) => void): Promise<MediaFile[]> {
    const pending = [...roots]
    const visited = new Set<string>()
    const found: MediaFile[] = []
    let foldersDone = 0
    while (pending.length) {
      const batch = pending.splice(0, maxConcurrent).filter((dir) => {
        const key = normalizePath(dir)
        if (visited.has(key)) return false
        visited.add(key)
        return true
      })
      const results = await Promise.all(batch.map((dir) => this.list(dir)))
      for (const items of results) {
        foldersDone++
        for (const item of items) {
          const name = item.path.replace(/\/$/, '').split('/').pop() ?? ''
          if (item.isDirectory) pending.push(item.path)
          else if (isVideo(name) && !isSample(name)) {
            const f: MediaFile = { serverID: this.config.id, path: item.path }
            if (item.size !== undefined) f.size = item.size
            if (item.modified !== undefined) f.modified = item.modified
            found.push(f)
          }
        }
      }
      progress?.(foldersDone)
    }
    return found
  }
}

const ENTITIES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" }
function decodeXml(s: string): string {
  return s.replace(/&(#x[0-9a-f]+|#\d+|\w+);/gi, (m, e: string) => {
    if (e[0] === '#') return String.fromCodePoint(e[1].toLowerCase() === 'x' ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10))
    return ENTITIES[e] ?? m
  })
}

/** Valor del primer elemento `name` (con o sin prefijo de espacio de nombres) dentro de `xml`. */
function tag(xml: string, name: string): string | undefined {
  const m = new RegExp(`<(?:[\\w.-]+:)?${name}\\b[^>]*?(?:/>|>([\\s\\S]*?)</(?:[\\w.-]+:)?${name}\\s*>)`, 'i').exec(xml)
  return m ? (m[1] ?? '') : undefined
}

/**
 * Parser de respuestas multistatus de PROPFIND. Con expresiones regulares en vez de DOMParser:
 * funciona igual en el navegador, en el worker de descargas y en los tests de Node.
 */
export function parsePropfind(xml: string): DAVItem[] {
  const items: DAVItem[] = []
  const re = /<(?:[\w.-]+:)?response\b[^>]*>([\s\S]*?)<\/(?:[\w.-]+:)?response\s*>/gi
  for (const m of xml.matchAll(re)) {
    const body = m[1]
    const value = decodeXml((tag(body, 'href') ?? '').trim())
    // Puede venir como ruta o como URL absoluta, normalmente con %-codificación.
    let raw = value
    if (/^https?:/i.test(value)) {
      try {
        raw = new URL(value).pathname
      } catch {
        /* se usa tal cual */
      }
    }
    const item: DAVItem = { path: safeDecode(raw), isDirectory: value.endsWith('/') }
    const rt = tag(body, 'resourcetype')
    if (rt && /<(?:[\w.-]+:)?collection\b/i.test(rt)) item.isDirectory = true
    const len = tag(body, 'getcontentlength')?.trim()
    if (len && /^\d+$/.test(len)) item.size = Number(len)
    const mod = tag(body, 'getlastmodified')?.trim()
    if (mod) {
      const t = Date.parse(mod)
      if (!Number.isNaN(t)) item.modified = t
    }
    const ct = tag(body, 'getcontenttype')?.trim()
    if (ct) item.contentType = decodeXml(ct)
    items.push(item)
  }
  return items
}

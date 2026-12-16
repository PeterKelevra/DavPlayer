// Agrupa los ficheros escaneados en películas y series y les asigna metadatos.
// Port de Packages/DavCore/Sources/DavCore/LibraryBuilder.swift.
import { isEpisode, parseFile } from './filenameParser.ts'
import { normalizedKey } from './filenameParser.ts'
import type { CinemetaClient } from './cinemeta.ts'
import {
  displayName,
  fileID,
  fileName,
  overrideFileKey,
  overrideGroupKey,
  type LibraryFile,
  type LibraryItem,
  type MatchOverride,
  type MediaFile,
  type MediaKind,
  type TitleMeta,
} from './models.ts'

export interface Group {
  key: string
  kind: MediaKind
  title: string
  year?: number
  files: LibraryFile[]
  /** Claves automáticas (sin mapeo) de los ficheros del grupo. */
  naturalKeys: Set<string>
  override?: MatchOverride
}

/**
 * Quita los ficheros repetidos: el mismo vídeo puede aparecer en varias carpetas del servidor
 * (en Real-Debrid, en /torrents y en /links si se ha reproducido). Mismo servidor, nombre y tamaño
 * = mismo fichero. Dos servidores con la misma URL y usuario cuentan como el mismo (`serverKey`).
 * Se conserva la copia descargada en el dispositivo (`preferred`), después la que
 * no está en /links y, si no, la de ruta más corta.
 */
export function dedupeFiles(
  files: MediaFile[],
  preferred: (f: MediaFile) => boolean = () => false,
  serverKey: (serverID: string) => string = (id) => id,
): MediaFile[] {
  const rank = (f: MediaFile) => [preferred(f) ? 0 : 1, /^\/links\//i.test(f.path) ? 1 : 0, f.path.length] as const
  const best = new Map<string, MediaFile>()
  const out: MediaFile[] = []
  for (const f of files) {
    if (f.size === undefined) {
      out.push(f)
      continue
    }
    const key = `${serverKey(f.serverID)}|${fileName(f).toLowerCase()}|${f.size}`
    const prev = best.get(key)
    if (!prev) best.set(key, f)
    else {
      const [a, b] = [rank(f), rank(prev)]
      const i = a.findIndex((v, n) => v !== b[n])
      if (i >= 0 && a[i] < b[i]) best.set(key, f)
    }
  }
  // Se respeta el orden original
  const keep = new Set([...best.values(), ...out])
  return files.filter((f) => keep.has(f))
}

/** Las películas se agrupan también por año (remakes con mismo título). */
export function naturalKey(kind: MediaKind, title: string, year: number | undefined): string {
  return `${kind}|${normalizedKey(title)}` + (kind === 'movie' ? `|${year ?? 0}` : '')
}

/**
 * Paso 1 (sin red): agrupar ficheros por título normalizado + tipo, aplicando los mapeos manuales
 * (`overrides`, con claves overrideFileKey / overrideGroupKey).
 */
export function groupFiles(files: MediaFile[], overrides: Record<string, MatchOverride> = {}): Group[] {
  const groups = new Map<string, Group>()
  for (const file of files) {
    const p = parseFile(file)
    const naturalKind: MediaKind = isEpisode(p) ? 'series' : 'movie'
    const natural = naturalKey(naturalKind, p.title, p.year)
    const id = fileID(file)
    const override = overrides[overrideFileKey(id)] ?? overrides[overrideGroupKey(natural)]

    const kind = override?.kind ?? naturalKind
    const title = override?.title ?? p.title
    const year = override ? override.year : p.year
    const key = override ? 'override|' + (override.imdbID ?? naturalKey(override.kind, override.title, override.year)) : natural
    const lf: LibraryFile = { id, file }
    if (p.season !== undefined) lf.season = p.season
    if (p.episode !== undefined) lf.episode = p.episode
    if (p.quality !== undefined) lf.quality = p.quality
    const g = groups.get(key)
    if (!g) {
      groups.set(key, { key, kind, title, year, files: [lf], naturalKeys: new Set([natural]), override })
    } else {
      g.files.push(lf)
      g.naturalKeys.add(natural)
      if (g.year === undefined && !override) g.year = p.year
    }
  }
  return [...groups.values()]
}

/** Ejecuta `fn` sobre `items` con como mucho `limit` tareas a la vez. */
export async function mapLimit<T, R>(items: T[], limit: number, fn: (item: T) => Promise<R>, onDone?: (done: number) => void) {
  const out: R[] = new Array(items.length)
  let next = 0
  let done = 0
  const worker = async () => {
    while (next < items.length) {
      const i = next++
      out[i] = await fn(items[i])
      onDone?.(++done)
    }
  }
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker))
  return out
}

/**
 * Paso 2: resolver metadatos en Cinemeta. Reutiliza los matches previos (`previous`) para no
 * volver a consultar títulos ya conocidos. Fusiona grupos que resuelven al mismo imdbID.
 */
export async function buildLibrary(opts: {
  files: MediaFile[]
  previous: LibraryItem[]
  cinemeta: CinemetaClient
  overrides?: Record<string, MatchOverride>
  maxConcurrent?: number
  progress?: (done: number, total: number) => void
}): Promise<LibraryItem[]> {
  const { files, previous, cinemeta, overrides = {}, maxConcurrent = 6, progress } = opts
  const groups = groupFiles(files, overrides)
  // Metadatos ya conocidos de la biblioteca anterior, por clave de grupo y por imdbID.
  const known = new Map<string, TitleMeta>()
  const byID = new Map<string, TitleMeta>()
  const addedAt = new Map<string, number>()
  for (const item of previous) {
    addedAt.set(item.id, item.addedAt)
    if (!item.meta) continue
    byID.set(item.meta.imdbID, item.meta)
    // Solo cacheamos por clave las identificaciones automáticas: un mapeo cambiado debe re-resolverse.
    if (!item.override) {
      for (const key of item.matchKeys ?? [naturalKey(item.kind, item.parsedTitle, item.parsedYear)]) known.set(key, item.meta)
    } else if (!item.override.imdbID) {
      const o = item.override
      known.set('override|' + naturalKey(o.kind, o.title, o.year), item.meta)
    }
  }

  const total = groups.length
  const resolved = await mapLimit(
    groups,
    maxConcurrent,
    async (g): Promise<[Group, TitleMeta | undefined]> => {
      const id = g.override?.imdbID
      if (id) {
        const m = byID.get(id)
        if (m && m.kind === g.kind) return [g, m]
        return [g, await cinemeta.meta(id, g.kind).catch(() => undefined)]
      }
      const m = known.get(g.key)
      if (m) return [g, m]
      return [g, await cinemeta.match(g.title, g.year, g.kind).catch(() => undefined)]
    },
    (done) => progress?.(done, total),
  )

  const items = new Map<string, LibraryItem>()
  const now = Date.now()
  for (const [g, meta] of resolved) {
    const id = meta?.imdbID ?? `local:${g.key}`
    const existing = items.get(id)
    if (existing) {
      existing.files.push(...g.files)
      existing.matchKeys = [...new Set([...(existing.matchKeys ?? []), ...g.naturalKeys])].sort()
      if (!existing.override && g.override) existing.override = g.override
    } else {
      const item: LibraryItem = {
        id,
        kind: g.kind,
        parsedTitle: g.title,
        files: g.files,
        addedAt: addedAt.get(id) ?? now,
        matchKeys: [...g.naturalKeys].sort(),
      }
      if (meta) item.meta = meta
      if (g.year !== undefined) item.parsedYear = g.year
      if (g.override) item.override = g.override
      items.set(id, item)
    }
  }
  const cmp = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0)
  const list = [...items.values()]
  for (const item of list) {
    item.files.sort(
      (a, b) => (a.season ?? 0) - (b.season ?? 0) || (a.episode ?? 0) - (b.episode ?? 0) || cmp(a.file.path, b.file.path),
    )
  }
  return list.sort((a, b) => (a.addedAt !== b.addedAt ? b.addedAt - a.addedAt : cmp(displayName(a), displayName(b))))
}

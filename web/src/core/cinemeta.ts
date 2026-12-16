// Cliente de Cinemeta (addon de metadatos público de Stremio, basado en IMDb). Sin API key.
// Port de Packages/DavCore/Sources/DavCore/CinemetaClient.swift.
import { normalizedKey } from './filenameParser.ts'
import type { EpisodeMeta, MediaKind, TitleMeta } from './models.ts'

export const CINEMETA_BASE = 'https://v3-cinemeta.strem.io'

export interface SearchResult {
  id: string
  name: string
  releaseInfo?: string
  poster?: string
  type?: string
}

interface RawVideo {
  season?: number
  episode?: number
  number?: number
  name?: string
  title?: string
  overview?: string
  description?: string
  thumbnail?: string
  released?: string
}

interface RawMeta {
  id?: string
  imdb_id?: string
  name: string
  year?: string
  releaseInfo?: string
  poster?: string
  background?: string
  logo?: string
  description?: string
  genres?: string[]
  genre?: string[]
  imdbRating?: string
  runtime?: string
  cast?: string[]
  videos?: RawVideo[]
}

export class CinemetaClient {
  private readonly base: string
  private readonly metaCache = new Map<string, Promise<TitleMeta>>()

  constructor(base: string = CINEMETA_BASE) {
    this.base = base
  }

  async search(query: string, kind: MediaKind): Promise<SearchResult[]> {
    const res = await fetch(`${this.base}/catalog/${kind}/top/search=${encodeURIComponent(query)}.json`)
    if (!res.ok) return []
    const json = (await res.json().catch(() => null)) as { metas?: SearchResult[] } | null
    return json?.metas ?? []
  }

  meta(imdbID: string, kind: MediaKind): Promise<TitleMeta> {
    const key = `${kind}|${imdbID}`
    let p = this.metaCache.get(key)
    if (!p) {
      p = (async () => {
        const res = await fetch(`${this.base}/meta/${kind}/${imdbID}.json`)
        if (!res.ok) throw new Error(`Cinemeta respondió ${res.status}`)
        const json = (await res.json()) as { meta?: RawMeta }
        if (!json.meta) throw new Error('Cinemeta no tiene ese título')
        return toTitleMeta(json.meta, kind, imdbID)
      })()
      this.metaCache.set(key, p)
      p.catch(() => this.metaCache.delete(key))
    }
    return p
  }

  /** Busca el mejor candidato para un título/año y devuelve sus metadatos completos. */
  async match(title: string, year: number | undefined, kind: MediaKind): Promise<TitleMeta | undefined> {
    let results = await this.search(title, kind)
    if (!results.length && kind === 'movie' && year !== undefined) results = await this.search(`${title} ${year}`, kind)
    const best = pickBest(results, title, year)
    return best ? this.meta(best.id, kind) : undefined
  }
}

export function pickBest(results: SearchResult[], title: string, year: number | undefined): SearchResult | undefined {
  const key = normalizedKey(title)
  const score = (r: SearchResult, index: number) => {
    let s = 100 - index * 5 // Cinemeta ya ordena por relevancia/popularidad
    const rKey = normalizedKey(r.name)
    if (rKey === key) s += 100
    else if (rKey.startsWith(key) || key.startsWith(rKey)) s += 30
    const start = r.releaseInfo ? parseInt(r.releaseInfo.slice(0, 4), 10) : NaN
    if (year !== undefined && !Number.isNaN(start)) {
      const diff = Math.abs(start - year)
      s += diff === 0 ? 80 : diff === 1 ? 40 : -diff * 10
    }
    return s
  }
  let best: SearchResult | undefined
  let bestScore = -Infinity
  results.forEach((r, i) => {
    const s = score(r, i)
    // Como max(by:) de Swift: ante empate gana el primero (el más relevante para Cinemeta)
    if (s > bestScore) {
      best = r
      bestScore = s
    }
  })
  return best
}

function toTitleMeta(m: RawMeta, kind: MediaKind, fallbackID: string): TitleMeta {
  const episodes: EpisodeMeta[] = []
  for (const v of m.videos ?? []) {
    const e = v.episode ?? v.number
    if (v.season === undefined || e === undefined) continue
    episodes.push(
      clean({
        season: v.season,
        episode: e,
        name: v.name ?? v.title,
        overview: v.overview ?? v.description,
        thumbnail: v.thumbnail,
        released: v.released,
      }),
    )
  }
  episodes.sort((a, b) => a.season - b.season || a.episode - b.episode)
  return clean({
    imdbID: m.imdb_id ?? m.id ?? fallbackID,
    kind,
    name: m.name,
    year: m.releaseInfo ?? m.year,
    // Póster en tamaño medio en vez del "small" por defecto.
    poster: m.poster?.replace('/poster/small/', '/poster/medium/'),
    background: m.background,
    logo: m.logo,
    description: m.description,
    genres: m.genres ?? m.genre ?? [],
    imdbRating: m.imdbRating,
    runtime: m.runtime,
    cast: m.cast ?? [],
    episodes,
  })
}

/** Quita las claves con valor undefined o vacío (para guardar objetos compactos). */
function clean<T extends object>(o: T): T {
  for (const k of Object.keys(o) as (keyof T)[]) {
    if (o[k] === undefined || o[k] === null || o[k] === '') delete o[k]
  }
  return o
}

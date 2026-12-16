// Port de Packages/DavCore/Sources/DavCore/FilenameParser.swift.
import { isVideo, parentFolderName, fileName, type MediaFile } from './models.ts'

/** Resultado de interpretar un nombre de fichero/carpeta de release. */
export interface ParsedName {
  title: string
  year?: number
  season?: number
  episode?: number
  quality?: string
  /** Parte de una película dividida en varios ficheros (CD1, comunidad2…). */
  part?: number
}

export const isEpisode = (p: ParsedName) => p.episode !== undefined

// S01E02, S01.E02, S01 E02, S1E2 (también multi-episodio S01E01E02 → toma el primero)
const seRegex = /\bS(\d{1,2})[ ._-]?E(\d{1,3})/i
// 1x02
const xRegex = /\b(\d{1,2})x(\d{2,3})\b/i
// "Season 1 Episode 2", "Temporada 1 Capitulo 2"
const longRegex = /\b(?:season|temporada)[ ._-]*(\d{1,2})[ ._-]*(?:episode|episodio|cap[ií]tulo|cap)[ ._-]*(\d{1,3})/i
// Cap.102 (formato habitual en releases españolas: 1 → temporada, 02 → episodio)
const capRegex = /\bcap[ ._-]?(\d)(\d{2})\b/i
// Solo temporada: S01, Season 1, Temporada 1
const seasonOnlyRegex = /\b(?:S(\d{1,2})|(?:season|temporada)[ ._-]*(\d{1,2}))\b/i
const yearRegex = /(?:^|[ ._(\[-])((?:19|20)\d{2})(?:$|[ ._)\]-])/dgi
// 1080p, 720p, BD1080, M1080, "1080 px", 4K, UHD
const qualityRegex = /\b(?:bd|m|hd)?(2160|1080|720|576|480)(?:p|i| ?px)?\b|\b(4k|uhd)\b/i
// Dominios de webs de descargas: www.sitio.com, sitio2020.com, [www.sitio.net]
const domainRegex = /[\[(]?\b(?:www\.)?[a-z0-9-]+\.(?:com|net|org|info)\b[\])]?/gi
// Número de parte pegado a la palabra antes de la calidad: "comunidad1M1080" → "comunidad cd1 M1080"
const gluedPartRegex = /([a-z])(\d{1,2})((?:m|bd|hd)?(?:2160|1080|720|480)p?)\b/gi
// Marcadores explícitos de parte. No se usa "Part N" porque forma parte de títulos reales.
const partRegex = /\b(?:cd|disco?)[ ._-]?(\d{1,2})\b/i

/** Palabras a partir de las cuales el resto del nombre es "basura" técnica. */
const junkRegex =
  /\b(2160p|1080p|1080i|720p|576p|480p|4k|uhd|hdr10?|dv|dovi|bluray|blu-ray|bdrip|brrip|bdremux|remux|bd(?:2160|1080|720)|m(?:2160|1080|720)|microhd|\d{3,4} ?px|v\.? ?extendida|versi[oó]n extendida|web-?dl|webrip|web|hdtv|dvdrip|dvd|hdrip|x264|x265|h\.?264|h\.?265|hevc|avc|xvid|aac|ac3|eac3|dts|truehd|atmos|ddp?5\.1|10bit|proper|repack|extended|unrated|remastered|imax|multi|dual|castellano|spanish|latino|esp|subs?|vose|complete|completa)\b/i

/** Extrae título, año, temporada/episodio y calidad de nombres de release. */
export function parseName(rawName: string): ParsedName {
  let name = rawName
  if (isVideo(name)) name = name.replace(/\.[^.]*$/, '')
  // Quita etiquetas tipo [www.sitio.com] o [GRUPO] al inicio.
  name = name.replace(/^\s*\[[^\]]*\]\s*/, '')
  name = name.replace(domainRegex, ' ')
  name = name.replace(gluedPartRegex, '$1 cd$2 $3')

  let season: number | undefined
  let episode: number | undefined
  let cut = name.length

  const apply = (m: RegExpExecArray | null) => {
    if (!m) return false
    season = Number(m[1])
    episode = Number(m[2])
    cut = Math.min(cut, m.index)
    return true
  }

  if (!apply(seRegex.exec(name)) && !apply(longRegex.exec(name)) && !apply(xRegex.exec(name))) {
    apply(capRegex.exec(name))
  }
  const so = seasonOnlyRegex.exec(name)
  if (so && so.index > 0) {
    if (episode === undefined) season = Number(so[1] ?? so[2])
    cut = Math.min(cut, so.index)
  }

  // Año: el último año plausible antes del corte (evita "2001: A Space Odyssey" como año).
  let year: number | undefined
  const years = [...name.matchAll(yearRegex)].filter((m) => m.indices![1]![0] > 0)
  const y = years.findLast((m) => m.indices![1]![0] < cut) ?? (episode === undefined ? years.at(-1) : undefined)
  if (y) {
    year = Number(y[1])
    cut = Math.min(cut, y.index)
  }

  const j = junkRegex.exec(name)
  if (j && j.index > 0) cut = Math.min(cut, j.index)

  let part: number | undefined
  if (episode === undefined) {
    const m = partRegex.exec(name)
    if (m && m.index > 0) {
      part = Number(m[1])
      cut = Math.min(cut, m.index)
    }
  }

  let quality: string | undefined
  const q = qualityRegex.exec(name)
  if (q) {
    const value = (q[1] ?? q[2]).toLowerCase()
    quality = value === '4k' || value === 'uhd' ? '2160p' : value + 'p'
  }

  const title = cleanTitle(name.slice(0, cut))
  const out: ParsedName = { title: title || cleanTitle(name) }
  if (year !== undefined) out.year = year
  if (season !== undefined) out.season = season
  if (episode !== undefined) out.episode = episode
  if (quality !== undefined) out.quality = quality
  if (part !== undefined) out.part = part
  return out
}

/**
 * Combina la información del nombre de fichero con la de su carpeta (útil en packs de temporada
 * o películas con ficheros mal nombrados).
 */
export function parseFile(file: MediaFile): ParsedName {
  const parsed = parseName(fileName(file))
  const parentName = parentFolderName(file)
  const folder = parseName(parentName)
  if (parsed.season === undefined && parsed.episode !== undefined) parsed.season = folder.season ?? 1
  if (parsed.year === undefined && folder.year !== undefined) parsed.year = folder.year
  if (parsed.quality === undefined && folder.quality !== undefined) parsed.quality = folder.quality
  // Nombres de fichero genéricos ("01.mkv", "episode 3.mkv") → usar el título de la carpeta.
  const genericTitle =
    [...parsed.title].length < 2 || /^\d*$/.test(parsed.title) || parsed.title.toLowerCase().startsWith('episod')
  if (genericTitle && folder.title && parentName !== '/') {
    parsed.title = folder.title
    if (parsed.season === undefined && folder.season !== undefined) parsed.season = folder.season
  }
  return parsed
}

export function isSample(name: string): boolean {
  const lower = name.toLowerCase()
  return lower.includes('sample') || lower.startsWith('trailer') || lower.includes('-trailer')
}

export function cleanTitle(s: string): string {
  let t = s.replace(/[._]/g, ' ')
  t = t.replace(/[[({][^\])}]*$/, '')
  t = t.replace(/[[\](){}]/g, ' ')
  t = t.replace(/\s+-\s*$/, '')
  t = t.replace(/\s+/g, ' ')
  return t.replace(/^[ -]+|[ -]+$/g, '')
}

/** Normalización para agrupar/cachear: minúsculas, sin acentos ni signos. */
export function normalizedKey(title: string): string {
  return title
    .normalize('NFD')
    .replace(/\p{Diacritic}/gu, '')
    .toLowerCase()
    .replace(/&/g, 'and')
    .replace(/[^a-z0-9]+/g, ' ')
    .trim()
}

// Modelos del catálogo. Port de Packages/DavCore/Sources/DavCore/Models.swift.

export type MediaKind = 'movie' | 'series'

/** Configuración de un servidor WebDAV (Real-Debrid, Zurg, rclone, NAS…). */
export interface ServerConfig {
  id: string
  name: string
  /** URL base, p. ej. https://dav.real-debrid.com */
  baseURL: string
  username: string
  /** Carpetas a escanear, relativas a la base (p. ej. "/torrents", "/links"). */
  rootPaths: string[]
}

/** Un elemento devuelto por PROPFIND. */
export interface DAVItem {
  /** Ruta absoluta en el servidor, decodificada (p. ej. "/torrents/Movie (2020)/movie.mkv"). */
  path: string
  isDirectory: boolean
  size?: number
  /** Fecha de modificación (ms desde 1970). */
  modified?: number
  contentType?: string
}

/** Un fichero de vídeo descubierto en el WebDAV. */
export interface MediaFile {
  serverID: string
  path: string
  size?: number
  modified?: number
}

export interface EpisodeMeta {
  season: number
  episode: number
  name?: string
  overview?: string
  thumbnail?: string
  /** Fecha de emisión en ISO 8601. */
  released?: string
}

/** Metadatos de un título (película o serie) obtenidos de Cinemeta. */
export interface TitleMeta {
  imdbID: string
  kind: MediaKind
  name: string
  year?: string
  poster?: string
  background?: string
  logo?: string
  description?: string
  genres: string[]
  imdbRating?: string
  runtime?: string
  cast: string[]
  episodes: EpisodeMeta[]
}

/**
 * Identificación manual: con qué nombre/año/tipo buscar los metadatos y, opcionalmente,
 * qué resultado concreto usar. Se guarda asociada a los ficheros y se respeta en cada escaneo.
 */
export interface MatchOverride {
  title: string
  year?: number
  kind: MediaKind
  /** Resultado elegido a mano; vacío = la mejor coincidencia automática para `title`. */
  imdbID?: string
  updatedAt: number
}

export const overrideFileKey = (fileID: string) => `file:${fileID}`
export const overrideGroupKey = (key: string) => `group:${key}`

export interface LibraryFile {
  /** Id del fichero (servidor|ruta). */
  id: string
  file: MediaFile
  season?: number
  episode?: number
  quality?: string
}

/** Entrada del catálogo: un título con los ficheros que le corresponden. */
export interface LibraryItem {
  /** imdbID si hay match; si no, "local:<clave>". */
  id: string
  kind: MediaKind
  meta?: TitleMeta
  /** Título deducido del nombre de fichero (para elementos sin match). */
  parsedTitle: string
  parsedYear?: number
  files: LibraryFile[]
  addedAt: number
  /** Claves de agrupación automática de sus ficheros (para asociar mapeos manuales). */
  matchKeys?: string[]
  /** Identificación manual activa, si la hay. */
  override?: MatchOverride
}

export const fileID = (f: MediaFile) => `${f.serverID}|${f.path}`

export function fileName(f: MediaFile | string): string {
  const path = typeof f === 'string' ? f : f.path
  const trimmed = path.endsWith('/') ? path.slice(0, -1) : path
  return trimmed.split('/').pop() ?? trimmed
}

/** Nombre de la carpeta que contiene el fichero ("/" si está en la raíz). */
export function parentFolderName(f: MediaFile): string {
  const parts = f.path.split('/').filter(Boolean)
  return parts.length >= 2 ? parts[parts.length - 2] : '/'
}

export function fileExtension(name: string): string {
  const base = fileName(name)
  const i = base.lastIndexOf('.')
  return i > 0 ? base.slice(i + 1).toLowerCase() : ''
}

export const displayName = (item: LibraryItem) => item.meta?.name ?? item.parsedTitle
export const displayYear = (item: LibraryItem): string | undefined =>
  item.meta?.year ?? (item.parsedYear !== undefined ? String(item.parsedYear) : undefined)

/** Metadatos del episodio de un fichero de serie. */
export function episodeMeta(item: LibraryItem, file: LibraryFile): EpisodeMeta | undefined {
  if (file.episode === undefined) return undefined
  const s = file.season ?? 1
  return item.meta?.episodes.find((e) => e.season === s && e.episode === file.episode)
}

/** Título para el reproductor: "Serie · T1E2 · Nombre del episodio" o el de la película. */
export function playbackTitle(item: LibraryItem, file: LibraryFile): string {
  if (file.episode === undefined) return displayName(item)
  const ep = episodeMeta(item, file)
  return `${displayName(item)} · T${file.season ?? 1}E${file.episode}` + (ep?.name ? ` · ${ep.name}` : '')
}

export const VIDEO_EXTENSIONS = new Set(['mkv', 'mp4', 'm4v', 'avi', 'mov', 'wmv', 'ts', 'm2ts', 'webm', 'flv', 'mpg', 'mpeg', 'iso'])
export const isVideo = (name: string) => VIDEO_EXTENSIONS.has(fileExtension(name))

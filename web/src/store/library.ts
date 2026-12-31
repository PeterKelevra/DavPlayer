// Estado global: servidores, catálogo, progreso de reproducción e identificaciones manuales.
// Equivalente a App/Sources/Services/LibraryStore.swift.
import { create } from 'zustand'
import { CinemetaClient, type SearchResult } from '../core/cinemeta'
import { buildLibrary, dedupeFiles } from '../core/libraryBuilder'
import {
  fileID,
  overrideFileKey,
  overrideGroupKey,
  type LibraryFile,
  type LibraryItem,
  type MatchOverride,
  type MediaFile,
  type MediaKind,
  type ServerConfig,
} from '../core/models'
import { normalizePath, WebDAVClient } from '../core/webdav'
import { idb, persistSlice } from './idb'

export interface PlaybackProgress {
  /** Segundos. */
  position: number
  duration: number
  updatedAt: number
}

export const progressFraction = (p: PlaybackProgress) => (p.duration > 0 ? Math.min(1, p.position / p.duration) : 0)
export const isWatched = (p: PlaybackProgress | undefined) => !!p && progressFraction(p) > 0.92

interface LibraryState {
  loaded: boolean
  servers: ServerConfig[]
  /** Contraseñas por id de servidor (el navegador no tiene Llavero: van en IndexedDB). */
  passwords: Record<string, string>
  items: LibraryItem[]
  lastScan?: number
  progress: Record<string, PlaybackProgress>
  overrides: Record<string, MatchOverride>
  /** URL del proxy CORS (rd-proxy, ruta /dav). */
  proxyURL: string
  /** Idioma de la última pista de audio elegida (p. ej. spa): se elige solo en el siguiente vídeo. */
  audioLang: string
  isScanning: boolean
  scanStatus: string
  lastError?: string
}

const cinemeta = new CinemetaClient()
// El mismo proxy que real-debrid-media-manager (rd-proxy), que tiene la ruta /dav para WebDAV
// En desarrollo, el propio servidor de Vite hace de proxy (vite.config.ts)
const DEFAULT_PROXY = import.meta.env.DEV
  ? location.origin
  : import.meta.env.VITE_DAV_PROXY_URL || 'https://rd-proxy.peterkelevra.workers.dev'

export const useLibrary = create<LibraryState>()(() => ({
  loaded: false,
  servers: [],
  passwords: {},
  items: [],
  progress: {},
  overrides: {},
  proxyURL: DEFAULT_PROXY,
  audioLang: '',
  isScanning: false,
  scanStatus: '',
}))

const set = useLibrary.setState
const get = useLibrary.getState

/** Lee de IndexedDB el estado guardado. Se llama una vez al arrancar. */
export async function loadLibrary() {
  const [servers, passwords, items, lastScan, progress, overrides, proxyURL, audioLang] = await Promise.all([
    idb.get<ServerConfig[]>('servers'),
    idb.get<Record<string, string>>('passwords'),
    idb.get<LibraryItem[]>('library'),
    idb.get<number>('lastScan'),
    idb.get<Record<string, PlaybackProgress>>('progress'),
    idb.get<Record<string, MatchOverride>>('overrides'),
    idb.get<string>('proxyURL'),
    idb.get<string>('audioLang'),
  ])
  set({
    loaded: true,
    servers: servers ?? [],
    passwords: passwords ?? {},
    items: items ?? [],
    lastScan,
    progress: progress ?? {},
    overrides: overrides ?? {},
    proxyURL: proxyURL ?? DEFAULT_PROXY,
    audioLang: audioLang ?? '',
  })
  persistSlice(useLibrary, 'servers', (s) => s.servers)
  persistSlice(useLibrary, 'passwords', (s) => s.passwords)
  persistSlice(useLibrary, 'progress', (s) => s.progress, 1000)
  persistSlice(useLibrary, 'overrides', (s) => s.overrides)
  persistSlice(useLibrary, 'library', (s) => s.items, 800)
  persistSlice(useLibrary, 'lastScan', (s) => s.lastScan)
  persistSlice(useLibrary, 'proxyURL', (s) => s.proxyURL)
  persistSlice(useLibrary, 'audioLang', (s) => s.audioLang)
}

export function setAudioLang(audioLang: string) {
  set({ audioLang })
}

// MARK: - Consultas


export function findFile(fileId: string): { item: LibraryItem; file: LibraryFile } | undefined {
  for (const item of get().items) {
    const file = item.files.find((f) => f.id === fileId)
    if (file) return { item, file }
  }
  return undefined
}

/** "Continuar viendo": lo empezado (más de un minuto) y sin terminar, lo más reciente primero. */
export function continueWatching(
  items: LibraryItem[],
  progress: Record<string, PlaybackProgress>,
): { item: LibraryItem; file: LibraryFile }[] {
  const byFile = new Map<string, { item: LibraryItem; file: LibraryFile }>()
  for (const item of items) for (const file of item.files) if (!byFile.has(file.id)) byFile.set(file.id, { item, file })
  return Object.entries(progress)
    .filter(([, p]) => !isWatched(p) && p.position > 60)
    .sort((a, b) => b[1].updatedAt - a[1].updatedAt)
    .flatMap(([id]) => byFile.get(id) ?? [])
    .slice(0, 20)
}

export function isPasswordMissing(serverID: string): boolean {
  return !get().passwords[serverID]
}

export function clientFor(serverID: string): WebDAVClient | undefined {
  const s = get()
  const server = s.servers.find((x) => x.id === serverID)
  return server ? new WebDAVClient(server, s.passwords[serverID] ?? '', s.proxyURL) : undefined
}

/** URL con credenciales embebidas, para VLC y para copiar el enlace. */
export function streamURL(file: MediaFile): string | undefined {
  return clientFor(file.serverID)?.authenticatedURL(file.path)
}

// MARK: - Servidores

export function saveServer(server: ServerConfig, password?: string) {
  const s = get()
  const servers = s.servers.some((x) => x.id === server.id)
    ? s.servers.map((x) => (x.id === server.id ? server : x))
    : [...s.servers, server]
  set({ servers, passwords: password ? { ...s.passwords, [server.id]: password } : s.passwords })
}

export function deleteServer(server: ServerConfig) {
  const s = get()
  const passwords = { ...s.passwords }
  delete passwords[server.id]
  const items = s.items
    .map((item) => ({ ...item, files: item.files.filter((f) => f.file.serverID !== server.id) }))
    .filter((item) => item.files.length > 0)
  set({ servers: s.servers.filter((x) => x.id !== server.id), passwords, items })
}

export async function testConnection(server: ServerConfig, password: string): Promise<number> {
  const client = new WebDAVClient(server, password, get().proxyURL)
  return (await client.list(server.rootPaths[0] ?? '/')).length
}

export function setProxyURL(proxyURL: string) {
  set({ proxyURL: proxyURL.trim().replace(/\/+$/, '') })
}

// MARK: - Escaneo

export async function refreshIfStale() {
  const s = get()
  if (!s.servers.length || !navigator.onLine) return
  if (s.lastScan && Date.now() - s.lastScan < 60 * 60_000) return
  await scan()
}

/** Ficheros descargados en el dispositivo: siguen en el catálogo aunque desaparezcan del WebDAV. */
let isDownloaded: (fileId: string) => boolean = () => false
export function setDownloadedCheck(fn: (fileId: string) => boolean) {
  isDownloaded = fn
}

export async function scan() {
  if (get().isScanning) return
  set({ isScanning: true, lastError: undefined })
  try {
    const files: MediaFile[] = []
    const errors: string[] = []
    const previousFiles = get().items.flatMap((i) => i.files.map((f) => f.file))
    for (const server of get().servers) {
      const client = clientFor(server.id)
      if (!client) continue
      set({ scanStatus: `Explorando ${server.name}…` })
      const previous = previousFiles.filter((f) => f.serverID === server.id)
      try {
        const result = await client.scanVideos(server.rootPaths, 6, (folders) =>
          set({ scanStatus: `Explorando ${server.name}… ${folders} carpetas` }),
        )
        files.push(...result.files)
        if (result.failedFolders.length) {
          // De las carpetas que no se pudieron leer se conserva lo que ya se conocía
          const prefixes = result.failedFolders.map((d) => normalizePath(d) + '/')
          const found = new Set(result.files.map(fileID))
          files.push(...previous.filter((f) => !found.has(fileID(f)) && prefixes.some((p) => normalizePath(f.path).startsWith(p))))
          const n = result.failedFolders.length
          errors.push(`${server.name}: no se ${n === 1 ? 'pudo' : 'pudieron'} leer ${n} ${n === 1 ? 'carpeta' : 'carpetas'} (${result.firstError ?? 'error'}). Vuelve a escanear más tarde.`)
        }
      } catch (e) {
        errors.push(`${server.name}: ${e instanceof Error ? e.message : String(e)}`)
        // Si falla el servidor entero, se conservan sus ficheros anteriores.
        files.push(...previous)
      }
    }
    const known = new Set(files.map(fileID))
    files.push(...previousFiles.filter((f) => !known.has(fileID(f)) && isDownloaded(fileID(f))))

    set({ scanStatus: 'Buscando información…' })
    const items = await buildLibrary({
      files: dedupeFiles(
        files,
        (f) => isDownloaded(fileID(f)),
        // El mismo servidor añadido dos veces (misma URL y usuario) cuenta como uno
        (id) => {
          const s = get().servers.find((x) => x.id === id)
          return s ? `${s.baseURL.toLowerCase().replace(/\/+$/, '')}|${s.username}` : id
        },
      ),
      previous: get().items,
      cinemeta,
      overrides: get().overrides,
      progress: (done, total) => set({ scanStatus: `Buscando información… ${done}/${total}` }),
    })
    set({ items, lastScan: Date.now(), lastError: errors.length ? errors.join('\n') : undefined })
  } finally {
    set({ isScanning: false, scanStatus: '' })
  }
}

/** Recalcula el catálogo con los ficheros ya conocidos (sin volver a explorar el WebDAV). */
export async function rebuild() {
  const files = get().items.flatMap((i) => i.files.map((f) => f.file))
  const items = await buildLibrary({ files, previous: get().items, cinemeta, overrides: get().overrides })
  set({ items })
}

export const searchCinemeta = (query: string, kind: MediaKind): Promise<SearchResult[]> =>
  cinemeta.search(query, kind).catch(() => [])

// MARK: - Identificación manual

/** Mapeo que afecta a un fichero concreto (propio o heredado de su nombre detectado). */
export function overrideFor(file: LibraryFile, item: LibraryItem): MatchOverride | undefined {
  const o = get().overrides
  return o[overrideFileKey(file.id)] ?? (item.matchKeys ?? []).map((k) => o[overrideGroupKey(k)]).find(Boolean)
}

export function itemIDContaining(file: LibraryFile | undefined): string | undefined {
  if (!file) return undefined
  return get().items.find((i) => i.files.some((f) => f.id === file.id))?.id
}

function withoutKeys(overrides: Record<string, MatchOverride>, files: LibraryFile[], groupKeys: string[]) {
  const next = { ...overrides }
  for (const f of files) delete next[overrideFileKey(f.id)]
  for (const k of groupKeys) delete next[overrideGroupKey(k)]
  return next
}

/**
 * Asocia un mapeo manual a `files` (por defecto, todos los del elemento). Si se aplica a todos,
 * también se asocia a su nombre detectado para que los ficheros nuevos con ese nombre lo hereden;
 * si es solo a algunos (p. ej. un torrent con varias películas), queda solo en esos ficheros.
 * Devuelve el id del elemento en el que acaban esos ficheros.
 */
export async function setOverride(
  item: LibraryItem,
  files: LibraryFile[] | undefined,
  o: { title: string; year?: number; kind: MediaKind; imdbID?: string },
): Promise<string | undefined> {
  const scope = files ?? item.files
  const whole = scope.length === item.files.length && scope.every((f) => item.files.some((x) => x.id === f.id))
  const override: MatchOverride = { ...o, updatedAt: Date.now() }
  if (override.year === undefined) delete override.year
  if (!override.imdbID) delete override.imdbID
  const next = withoutKeys(get().overrides, scope, whole ? (item.matchKeys ?? []) : [])
  for (const f of scope) next[overrideFileKey(f.id)] = override
  if (whole) for (const k of item.matchKeys ?? []) next[overrideGroupKey(k)] = override
  set({ overrides: next })
  await rebuild()
  return itemIDContaining(scope[0])
}

/** Vuelve a la identificación automática para `files` (por defecto, todos los del elemento). */
export async function clearOverride(item: LibraryItem, files?: LibraryFile[]): Promise<string | undefined> {
  const scope = files ?? item.files
  const whole = scope.length === item.files.length
  set({ overrides: withoutKeys(get().overrides, scope, whole ? (item.matchKeys ?? []) : []) })
  await rebuild()
  return itemIDContaining(scope[0])
}

// MARK: - Progreso

export function updateProgress(fileId: string, position: number, duration: number) {
  if (!(duration > 0)) return
  set((s) => ({ progress: { ...s.progress, [fileId]: { position, duration, updatedAt: Date.now() } } }))
}

export function markWatched(fileId: string, watched: boolean) {
  set((s) => {
    const progress = { ...s.progress }
    if (watched) {
      const d = progress[fileId]?.duration ?? 1
      progress[fileId] = { position: d, duration: d, updatedAt: Date.now() }
    } else delete progress[fileId]
    return { progress }
  })
}

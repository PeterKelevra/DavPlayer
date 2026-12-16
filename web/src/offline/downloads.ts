// Descargas para ver sin conexión. Equivalente a App/Sources/Services/DownloadManager.swift.
//
// Los ficheros se guardan en OPFS (almacenamiento privado del navegador) desde un worker.
// Diferencia con la app nativa: el navegador no descarga con la app cerrada o en segundo plano
// (iOS suspende la PWA). Al volver a abrirla, las descargas que estaban en curso se reanudan
// desde donde se quedaron.
import { create } from 'zustand'
import { displayName, fileExtension, type LibraryFile, type LibraryItem, type MediaFile } from '../core/models'
import { formatBytes } from '../core/misc'
import { idb, persistSlice } from '../store/idb'
import { clientFor, isPasswordMissing, setDownloadedCheck } from '../store/library'
import { precacheDecoders } from '../player/libmedia'
import { notifyDownload, requestNotificationPermission } from './notify'
import DownloadWorker from './download.worker.ts?worker'
import type { StartMessage, WorkerIn, WorkerOut } from './download.worker'

export type DownloadState = 'queued' | 'downloading' | 'paused' | 'completed' | 'failed'

export interface DownloadRecord {
  /** Id del fichero (servidor|ruta). */
  id: string
  file: MediaFile
  itemID: string
  title: string
  /** "T01 · E02" para episodios. */
  subtitle?: string
  posterURL?: string
  /** Nombre del fichero en OPFS. */
  storeName: string
  state: DownloadState
  bytesWritten: number
  totalBytes: number
  errorMessage?: string
  createdAt: number
}

export const downloadFraction = (r: DownloadRecord) => (r.totalBytes > 0 ? r.bytesWritten / r.totalBytes : 0)

/** Descargas a la vez (el resto espera en cola). */
const MAX_ACTIVE = 2

export const useDownloads = create<{ records: Record<string, DownloadRecord> }>()(() => ({ records: {} }))
const get = () => useDownloads.getState().records

function update(id: string, patch: Partial<DownloadRecord> | null) {
  useDownloads.setState((s) => {
    const records = { ...s.records }
    if (patch === null) delete records[id]
    else if (records[id]) records[id] = { ...records[id], ...patch }
    return { records }
  })
}

const workers = new Map<string, Worker>()

export async function loadDownloads() {
  const saved = (await idb.get<Record<string, DownloadRecord>>('downloads')) ?? {}
  // Lo que estaba en curso al cerrar la app vuelve a la cola (se reanuda desde lo ya escrito)
  for (const r of Object.values(saved)) {
    if (r.state === 'downloading') r.state = 'queued'
  }
  // Las completas deben seguir en disco
  const dir = await offlineDir(false).catch(() => null)
  for (const r of Object.values(saved)) {
    if (r.state !== 'completed') continue
    const ok = dir ? await dir.getFileHandle(r.storeName).then(() => true, () => false) : false
    if (!ok) delete saved[r.id]
  }
  useDownloads.setState({ records: saved })
  persistSlice(useDownloads, 'downloads', (s) => s.records, 1500)
  setDownloadedCheck(isDownloaded)
  pump()
}

// MARK: - Consultas

export const isDownloaded = (fileId: string) => get()[fileId]?.state === 'completed'

/** Para el icono de la carátula: undefined = nada descargado, true = todo, false = parcialmente. */
export function downloadBadge(records: Record<string, DownloadRecord>, item: LibraryItem): boolean | undefined {
  const done = item.files.filter((f) => records[f.id]?.state === 'completed').length
  if (!done) return undefined
  return item.kind === 'movie' || done === item.files.length
}

export const usedBytes = (records: Record<string, DownloadRecord>) =>
  Object.values(records)
    .filter((r) => r.state === 'completed')
    .reduce((n, r) => n + Math.max(r.totalBytes, r.file.size ?? 0), 0)

async function offlineDir(create: boolean) {
  const root = await navigator.storage.getDirectory()
  return root.getDirectoryHandle('offline', { create })
}

/** El fichero descargado, como File (para reproducirlo con libmedia), o undefined si no está. */
export async function localFile(fileId: string): Promise<File | undefined> {
  const r = get()[fileId]
  if (r?.state !== 'completed') return undefined
  try {
    return await (await (await offlineDir(false)).getFileHandle(r.storeName)).getFile()
  } catch {
    return undefined
  }
}

/** Espacio libre estimado para la web (bytes), o undefined si el navegador no lo informa. */
export async function freeBytes(): Promise<number | undefined> {
  const est = await navigator.storage?.estimate?.()
  if (!est || est.quota === undefined || est.usage === undefined) return undefined
  return est.quota - est.usage
}

export const offlineSupported = () => typeof navigator.storage?.getDirectory === 'function'

// MARK: - Acciones

async function storeNameFor(id: string, path: string): Promise<string> {
  const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(id))
  const hex = [...new Uint8Array(hash)].slice(0, 16).map((b) => b.toString(16).padStart(2, '0')).join('')
  const ext = fileExtension(path)
  return ext ? `${hex}.${ext}` : hex
}

let askedPersist = false

export async function download(lf: LibraryFile, item: LibraryItem) {
  // Permiso para avisar al terminar: se pide aquí, dentro del toque y antes de cualquier await
  requestNotificationPermission()
  const current = get()[lf.id]
  if (current && current.state !== 'failed' && current.state !== 'paused') return
  if (current) return resume(lf.id)
  const free = await freeBytes()
  if (free !== undefined && lf.file.size && free < lf.file.size) {
    throw new Error(`No hay espacio: hacen falta ${formatBytes(lf.file.size)} y quedan ${formatBytes(free)}`)
  }
  // Que el navegador no borre las descargas por falta de espacio, y los decodificadores para verlas sin red
  if (!askedPersist) {
    askedPersist = true
    void navigator.storage?.persist?.().catch(() => false)
    precacheDecoders()
  }
  const record: DownloadRecord = {
    id: lf.id,
    file: lf.file,
    itemID: item.id,
    title: displayName(item),
    storeName: await storeNameFor(lf.id, lf.file.path),
    state: 'queued',
    bytesWritten: 0,
    totalBytes: lf.file.size ?? 0,
    createdAt: Date.now(),
  }
  if (lf.episode !== undefined) {
    record.subtitle = `T${String(lf.season ?? 1).padStart(2, '0')} · E${String(lf.episode).padStart(2, '0')}`
  }
  if (item.meta?.poster) record.posterURL = item.meta.poster
  useDownloads.setState((s) => ({ records: { ...s.records, [lf.id]: record } }))
  pump()
}

export function pause(id: string) {
  const w = workers.get(id)
  if (w) w.postMessage({ type: 'pause' } satisfies WorkerIn)
  else if (get()[id]?.state === 'queued') update(id, { state: 'paused' })
}

export function resume(id: string) {
  const r = get()[id]
  if (!r || r.state === 'completed' || r.state === 'downloading') return
  update(id, { state: 'queued', errorMessage: undefined })
  pump()
}

export async function remove(id: string) {
  const r = get()[id]
  const w = workers.get(id)
  if (w) {
    w.terminate()
    workers.delete(id)
  }
  update(id, null)
  if (r) {
    // Tras terminar el worker, el navegador tarda un momento en soltar el fichero
    for (let i = 0; i < 5; i++) {
      try {
        await (await offlineDir(false)).removeEntry(r.storeName)
        break
      } catch (e) {
        if (e instanceof DOMException && e.name === 'NotFoundError') break
        await new Promise((res) => setTimeout(res, 300))
      }
    }
  }
  pump()
}

/** Arranca las descargas en cola hasta llegar al máximo simultáneo. */
function pump() {
  const records = Object.values(get())
  let active = records.filter((r) => r.state === 'downloading').length
  for (const r of records.sort((a, b) => a.createdAt - b.createdAt)) {
    if (active >= MAX_ACTIVE) break
    if (r.state !== 'queued' || workers.has(r.id)) continue
    if (start(r)) active++
  }
}

const recordName = (r: DownloadRecord) => r.title + (r.subtitle ? ` · ${r.subtitle}` : '')

function start(r: DownloadRecord): boolean {
  const client = clientFor(r.file.serverID)
  if (!client) {
    update(r.id, { state: 'failed', errorMessage: 'Servidor no encontrado' })
    return false
  }
  if (isPasswordMissing(r.file.serverID)) {
    update(r.id, { state: 'failed', errorMessage: `Falta la contraseña del servidor «${client.config.name}». Vuelve a escribirla en Ajustes.` })
    return false
  }
  if (!navigator.onLine) return false
  const worker = new DownloadWorker()
  workers.set(r.id, worker)
  update(r.id, { state: 'downloading', errorMessage: undefined })
  const finish = () => {
    worker.terminate()
    workers.delete(r.id)
    pump()
  }
  worker.onmessage = (e: MessageEvent<WorkerOut>) => {
    const m = e.data
    if (!get()[r.id]) return finish()
    if (m.type === 'progress') {
      update(r.id, { bytesWritten: m.received, ...(m.size ? { totalBytes: m.size } : {}) })
    } else if (m.type === 'done') {
      update(r.id, { state: 'completed', bytesWritten: m.size, totalBytes: m.size })
      void notifyDownload(recordName(r))
      finish()
    } else if (m.type === 'paused') {
      update(r.id, { state: 'paused', bytesWritten: m.received })
      finish()
    } else {
      update(r.id, { state: 'failed', errorMessage: m.message, bytesWritten: m.received })
      void notifyDownload(recordName(r), m.message)
      finish()
    }
  }
  worker.onerror = (e) => {
    const message = e.message || 'Error en la descarga'
    update(r.id, { state: 'failed', errorMessage: message })
    void notifyDownload(recordName(r), message)
    finish()
  }
  const msg: StartMessage = {
    type: 'start',
    name: r.storeName,
    url: client.requestURL(r.file.path),
    headers: { Authorization: client.authorizationHeader },
    size: r.totalBytes,
    resume: r.bytesWritten > 0,
  }
  worker.postMessage(msg)
  return true
}

// Al recuperar la conexión, se reanuda lo que esperaba en cola
addEventListener('online', () => pump())

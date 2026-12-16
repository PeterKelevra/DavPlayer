// Subtítulos descargados, guardados con cada fichero de vídeo (sirven también sin conexión).
// Equivalente a App/Sources/Services/SubtitleStore.swift.
import { create } from 'zustand'
import { decodeSubtitle, searchSubtitles, srtToVtt, subtitleDisplayName, type SubtitleResult } from '../core/subtitles'
import type { LibraryFile, LibraryItem } from '../core/models'
import { idb, persistSlice } from './idb'

export interface SavedSubtitle {
  /** Id del subtítulo en OpenSubtitles. */
  id: string
  lang: string
  name: string
}

interface SubtitleState {
  /** fileID del vídeo → subtítulos descargados. */
  saved: Record<string, SavedSubtitle[]>
  /** fileID del vídeo → último subtítulo descargado elegido (se activa solo al reproducir). */
  selected: Record<string, string>
  /** fileID del vídeo → desfase en segundos (+ = aparecen más tarde). */
  delays: Record<string, number>
}

export const useSubtitles = create<SubtitleState>()(() => ({ saved: {}, selected: {}, delays: {} }))
const set = useSubtitles.setState
const get = useSubtitles.getState

const textKey = (fileId: string, subId: string) => `sub:${fileId}:${subId}`

export async function loadSubtitles() {
  const state = await idb.get<SubtitleState>('subtitles')
  if (state) set({ saved: state.saved ?? {}, selected: state.selected ?? {}, delays: state.delays ?? {} })
  persistSlice(useSubtitles, 'subtitles', (s) => s)
}

export const subtitleDelay = (fileId: string) => get().delays[fileId] ?? 0

export function setSubtitleDelay(fileId: string, seconds: number) {
  set((s) => {
    const delays = { ...s.delays }
    if (seconds === 0) delete delays[fileId]
    else delays[fileId] = seconds
    return { delays }
  })
}

export function search(item: LibraryItem, file: LibraryFile): Promise<SubtitleResult[]> {
  const imdbID = item.meta?.imdbID
  if (!imdbID) return Promise.resolve([])
  return file.episode !== undefined ? searchSubtitles(imdbID, file.season ?? 1, file.episode) : searchSubtitles(imdbID)
}

/** El subtítulo guardado, en WebVTT. */
export async function subtitleText(fileId: string, subId: string): Promise<string | undefined> {
  return idb.get<string>(textKey(fileId, subId))
}

/** Descarga (o reutiliza) un subtítulo y lo marca como elegido para ese vídeo. */
export async function downloadSubtitle(result: SubtitleResult, fileId: string): Promise<SavedSubtitle> {
  const existing = get().saved[fileId]?.find((s) => s.id === result.id)
  if (existing && (await subtitleText(fileId, existing.id))) {
    select(existing.id, fileId)
    return existing
  }
  const res = await fetch(result.url)
  if (!res.ok) throw new Error(`HTTP ${res.status}`)
  const vtt = srtToVtt(decodeSubtitle(await res.arrayBuffer()))
  await idb.set(textKey(fileId, result.id), vtt)
  const sub: SavedSubtitle = { id: result.id, lang: result.lang, name: subtitleDisplayName(result) }
  set((s) => ({ saved: { ...s.saved, [fileId]: [...(s.saved[fileId] ?? []).filter((x) => x.id !== sub.id), sub] } }))
  select(sub.id, fileId)
  return sub
}

export function select(subId: string | undefined, fileId: string) {
  set((s) => {
    const selected = { ...s.selected }
    if (subId) selected[fileId] = subId
    else delete selected[fileId]
    return { selected }
  })
}

export async function deleteSubtitle(sub: SavedSubtitle, fileId: string) {
  await idb.del(textKey(fileId, sub.id)).catch(() => {})
  set((s) => {
    const selected = { ...s.selected }
    if (selected[fileId] === sub.id) delete selected[fileId]
    return { saved: { ...s.saved, [fileId]: (s.saved[fileId] ?? []).filter((x) => x.id !== sub.id) }, selected }
  })
}

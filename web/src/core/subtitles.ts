// Subtítulos del addon público de OpenSubtitles para Stremio (sin API key), por id de IMDb.
// Port de Packages/DavCore/Sources/DavCore/SubtitleClient.swift.

export const SUBTITLES_BASE = 'https://opensubtitles-v3.strem.io'

/** Idiomas que se buscan (por decisión de producto: solo español e inglés). */
export type SubtitleLanguage = 'spanish' | 'latinSpanish' | 'english'

export const SUBTITLE_LANGUAGES: SubtitleLanguage[] = ['spanish', 'latinSpanish', 'english']

export function subtitleLanguage(code: string): SubtitleLanguage | undefined {
  switch (code.toLowerCase()) {
    case 'spa':
    case 'es':
      return 'spanish'
    case 'spl':
    case 'spn':
    case 'ea':
    case 'es-419':
      return 'latinSpanish'
    case 'eng':
    case 'en':
      return 'english'
    default:
      return undefined
  }
}

export const LANGUAGE_NAME: Record<SubtitleLanguage, string> = {
  spanish: 'Español',
  latinSpanish: 'Español (Latinoamérica)',
  english: 'Inglés',
}

/** Subtítulo disponible online. */
export interface SubtitleResult {
  id: string
  url: string
  /** Código ISO 639-2 tal como lo da OpenSubtitles ("spa", "eng"…). */
  lang: string
  fileName?: string
  release?: string
}

export const subtitleDisplayName = (s: SubtitleResult) => s.release ?? s.fileName ?? `Subtítulo ${s.id}`

export async function searchSubtitles(imdbID: string, season?: number, episode?: number, base = SUBTITLES_BASE) {
  const path =
    season !== undefined && episode !== undefined
      ? `subtitles/series/${imdbID}:${season}:${episode}.json`
      : `subtitles/movie/${imdbID}.json`
  const res = await fetch(`${base}/${path}`)
  if (!res.ok) throw new Error(`OpenSubtitles respondió ${res.status}`)
  return parseSubtitles(await res.text())
}

export function parseSubtitles(text: string): SubtitleResult[] {
  const json = JSON.parse(text) as {
    subtitles?: { id?: string | number; url: string; lang: string; subtitleFileName?: string; movieReleaseName?: string }[]
  }
  const seen = new Set<string>()
  const order = (s: SubtitleResult) => SUBTITLE_LANGUAGES.indexOf(subtitleLanguage(s.lang)!)
  const out: SubtitleResult[] = []
  for (const r of json.subtitles ?? []) {
    if (!subtitleLanguage(r.lang) || !r.url) continue
    const id = r.id !== undefined ? String(r.id) : r.url
    if (seen.has(id)) continue
    seen.add(id)
    const s: SubtitleResult = { id, url: r.url, lang: r.lang }
    if (r.subtitleFileName) s.fileName = r.subtitleFileName
    if (r.movieReleaseName) s.release = r.movieReleaseName
    out.push(s)
  }
  // Orden estable por idioma: español, latino, inglés
  return out.map((s, i) => [s, i] as const).sort((a, b) => order(a[0]) - order(b[0]) || a[1] - b[1]).map(([s]) => s)
}

/** SRT (o VTT) → WebVTT, el formato que libmedia carga como subtítulo externo. */
export function srtToVtt(text: string): string {
  const body = text.replace(/^﻿/, '').replace(/\r/g, '')
  if (body.startsWith('WEBVTT')) return body
  return 'WEBVTT\n\n' + body.replace(/(\d{2}:\d{2}:\d{2}),(\d{3})/g, '$1.$2')
}

/** Decodifica un subtítulo descargado: UTF-8 y, si no es válido, Windows-1252 (muchos SRT antiguos). */
export function decodeSubtitle(buf: ArrayBuffer): string {
  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(buf)
  } catch {
    return new TextDecoder('windows-1252').decode(buf)
  }
}

// Utilidades sin dependencias del DOM: reproductores externos, géneros y formatos.

/** URL para abrir un stream en VLC (iOS/Android). Igual que ExternalPlayer.vlc en DavCore. */
export function vlcURL(stream: string): string {
  let encoded = ''
  for (const ch of stream) {
    if (/[A-Za-z0-9]/.test(ch)) encoded += ch
    else for (const b of new TextEncoder().encode(ch)) encoded += '%' + b.toString(16).toUpperCase().padStart(2, '0')
  }
  return `vlc-x-callback://x-callback-url/stream?url=${encoded}`
}

/** Cinemeta devuelve los géneros en inglés; los mostramos en castellano. */
const SPANISH_GENRES: Record<string, string> = {
  Action: 'Acción', Adventure: 'Aventura', Animation: 'Animación', Biography: 'Biografía',
  Comedy: 'Comedia', Crime: 'Crimen', Documentary: 'Documental', Drama: 'Drama',
  Family: 'Familia', Fantasy: 'Fantasía', 'Film-Noir': 'Cine negro', History: 'Historia',
  Horror: 'Terror', Music: 'Música', Musical: 'Musical', Mystery: 'Misterio',
  News: 'Noticias', 'Reality-TV': 'Reality', Romance: 'Romance', 'Sci-Fi': 'Ciencia ficción',
  'Science Fiction': 'Ciencia ficción', Sport: 'Deporte', 'Talk-Show': 'Entrevistas',
  'Game-Show': 'Concursos', Thriller: 'Suspense', War: 'Bélica', Western: 'Western',
}

export const genreName = (g: string) => SPANISH_GENRES[g] ?? g

/** Bytes en formato legible (1,2 GB), como ByteCountFormatter. */
export function formatBytes(n: number | undefined): string {
  if (!n || n <= 0) return '0 KB'
  const units = ['bytes', 'KB', 'MB', 'GB', 'TB']
  let i = 0
  let v = n
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000
    i++
  }
  return `${v.toLocaleString('es-ES', { maximumFractionDigits: i >= 3 ? 2 : i === 0 ? 0 : 1 })} ${units[i]}`
}

/** Segundos → 1:02:03 o 2:03. */
export function formatTime(seconds: number): string {
  if (!Number.isFinite(seconds)) return '--:--'
  const s = Math.max(0, Math.floor(seconds))
  const h = Math.floor(s / 3600)
  const m = Math.floor((s % 3600) / 60)
  const ss = String(s % 60).padStart(2, '0')
  return h ? `${h}:${String(m).padStart(2, '0')}:${ss}` : `${m}:${ss}`
}

/** Fecha relativa en castellano ("hace 5 minutos"). */
export function relativeTime(ms: number): string {
  const rtf = new Intl.RelativeTimeFormat('es', { numeric: 'auto' })
  const diff = (ms - Date.now()) / 1000
  const steps: [number, Intl.RelativeTimeFormatUnit][] = [
    [60, 'second'], [60, 'minute'], [24, 'hour'], [30, 'day'], [12, 'month'], [Infinity, 'year'],
  ]
  let v = diff
  for (const [size, unit] of steps) {
    if (Math.abs(v) < size) return rtf.format(Math.round(v), unit)
    v /= size
  }
  return ''
}

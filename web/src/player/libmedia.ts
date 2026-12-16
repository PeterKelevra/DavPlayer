// Carga diferida de libmedia (AVPlayer, en WASM) y utilidades que no necesitan una instancia.
import type AVPlayerType from '@libmedia/avplayer'

type LibmediaModule = typeof import('@libmedia/avplayer')

let modulePromise: Promise<LibmediaModule> | undefined
/** El módulo, una vez cargado (para usarlo de forma síncrona dentro de un toque). */
let loaded: LibmediaModule | undefined

/** Descarga libmedia (solo la primera vez). La ficha la pide al abrirse para que el Play sea inmediato. */
export function loadLibmedia(): Promise<LibmediaModule> {
  modulePromise ??= import('@libmedia/avplayer').then((m) => (loaded = m))
  return modulePromise
}

/**
 * Prepara el audio dentro del gesto del usuario (iOS/Safari exige crear y reanudar el
 * AudioContext en el mismo toque, sin await antes). Devuelve false si libmedia aún no estaba cargado.
 */
export function primeAudio(): boolean {
  const AVPlayer = loaded?.default as typeof AVPlayerType | undefined
  if (!AVPlayer) return false
  if (!AVPlayer.audioContext) AVPlayer.startAudioPipeline().catch(() => {})
  AVPlayer.audioContext?.resume().catch(() => {})
  return true
}

export const audioRunning = () => (loaded?.default as typeof AVPlayerType | undefined)?.audioContext?.state === 'running'

// Mismas comprobaciones que libmedia para elegir la variante de los decodificadores (simd > atomic > base)
function wasmSuffix(): string {
  const b64 = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0))
  try {
    if (WebAssembly.validate(b64('AGFzbQEAAAABBQFgAAF7AhIBA2VudgZtZW1vcnkCAwGAgAIDAgEACgoBCABBAP0ABAAL'))) return '-simd'
    if (WebAssembly.validate(b64('AGFzbQEAAAABBgFgAX8BfwISAQNlbnYGbWVtb3J5AgMBgIACAwIBAAcJAQVsb2FkOAAACgoBCAAgAP4SAAAL'))) return '-atomic'
  } catch {
    /* sin WebAssembly */
  }
  return ''
}

const WASM_BASE = 'https://cdn.jsdelivr.net/gh/zhaohappy/libmedia@1.4.0/dist'
const COMMON_DECODERS = ['h264', 'hevc', 'mpeg4', 'av1', 'vp9', 'aac', 'ac3', 'eac3', 'dca', 'mp3', 'opus', 'flac', 'vorbis']

/**
 * Pide al service worker que guarde ya los decodificadores más habituales: libmedia los descarga
 * del CDN al reproducir, y sin conexión no estarían si nunca se hubiera visto un vídeo con ese códec.
 */
export function precacheDecoders() {
  const sw = navigator.serviceWorker?.controller
  if (!sw) return
  const r = wasmSuffix()
  const urls = [
    ...COMMON_DECODERS.map((d) => `${WASM_BASE}/decode/${d}${r}.wasm`),
    `${WASM_BASE}/resample/resample${r}.wasm`,
    `${WASM_BASE}/stretchpitch/stretchpitch${r}.wasm`,
  ]
  sw.postMessage({ type: 'precache-wasm', urls })
}

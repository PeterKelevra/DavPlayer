// Reproductor propio con libmedia (AVPlayer en WASM): MKV, HEVC, AC3/DTS, subtítulos ASS/SRT/PGS…
// Equivalente a App/Sources/Player/PlayerView.swift + PlayerModel.swift. El vídeo se pinta en un
// canvas dentro de un <div>, así que iOS no cambia a su reproductor del sistema.
import { useCallback, useEffect, useRef, useState } from 'react'
import type AVPlayerType from '@libmedia/avplayer'
import { ArrowDownCircle, AudioLines, Captions, Check, Maximize, Minimize, Pause, Play, RotateCcw, RotateCw, Settings2, TriangleAlert, X } from 'lucide-react'
import { fileExtension, playbackTitle, type LibraryFile, type LibraryItem } from '../core/models'
import { formatTime } from '../core/misc'
import { isWatched, setAudioLang, updateProgress, useLibrary } from '../store/library'
import { setSubtitleDelay, subtitleDelay, subtitleText, useSubtitles, type SavedSubtitle } from '../store/subtitles'
import { Spinner, cn } from '../components/ui'
import { audioRunning, loadLibmedia } from './libmedia'
import { OptionsSheet, TracksSheet, type Track } from './PlayerSheets'
import { SubtitleSearchSheet } from './SubtitleSearch'

export interface PlayerSource {
  src: string | File
  /** Cabeceras para pedir el vídeo (Authorization), si es remoto. */
  headers?: Record<string, string>
  isLocal: boolean
}

// libmedia comparte hilos entre instancias: crear una nueva mientras la anterior se destruye hace
// que se pisen. Cada creación/destrucción va en cola (también protege del doble montaje de StrictMode).
let queue: Promise<void> = Promise.resolve()

const isIOS = () => /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)

const LANGS: Record<string, string> = {
  spa: 'Español', es: 'Español', eng: 'Inglés', en: 'Inglés', fre: 'Francés', fra: 'Francés', fr: 'Francés',
  ger: 'Alemán', deu: 'Alemán', de: 'Alemán', ita: 'Italiano', it: 'Italiano', por: 'Portugués', pt: 'Portugués',
  cat: 'Catalán', ca: 'Catalán', glg: 'Gallego', eus: 'Euskera', baq: 'Euskera', jpn: 'Japonés', ja: 'Japonés',
  kor: 'Coreano', chi: 'Chino', zho: 'Chino', rus: 'Ruso', ara: 'Árabe', lat: 'Español (Latinoamérica)',
}
const CODECS: Record<number, string> = {
  86018: 'AAC', 86019: 'AC3', 86056: 'E-AC3', 86020: 'DTS', 86017: 'MP3', 86076: 'Opus', 86028: 'FLAC', 86021: 'Vorbis', 86060: 'TrueHD',
}

const displayNames = (() => {
  try {
    return new Intl.DisplayNames(['es'], { type: 'language' })
  } catch {
    return undefined
  }
})()

/** Nombre del idioma en castellano (códigos de 2 o 3 letras: spa, hun, pt-BR…). */
function languageName(code: string): string {
  if (LANGS[code]) return LANGS[code]
  try {
    const n = displayNames?.of(code)
    if (n && n.toLowerCase() !== code) return n.charAt(0).toUpperCase() + n.slice(1)
  } catch {
    /* código no válido */
  }
  return code
}

type WebkitDocument = Document & {
  webkitFullscreenEnabled?: boolean
  webkitFullscreenElement?: Element | null
  webkitExitFullscreen?: () => void
}

/**
 * Pantalla completa del navegador (ordenador, iPad, Android; versiones antiguas de Safari con prefijo).
 * En el iPhone Safari no la permite para un <div>: allí el reproductor ya ocupa toda la pantalla,
 * y con la app instalada (pantalla de inicio) no hay barras del navegador.
 */
const fullscreenSupported = () => !!(document.fullscreenEnabled || (document as WebkitDocument).webkitFullscreenEnabled)
const fullscreenElement = () => document.fullscreenElement ?? (document as WebkitDocument).webkitFullscreenElement ?? null

type Stream = ReturnType<AVPlayerType['getStreams']>[number]

function trackLabel(s: Stream, i: number, withCodec: boolean): string {
  const md = (s.metadata ?? {}) as Record<string, unknown>
  const lang = typeof md.language === 'string' && md.language !== 'und' ? md.language.toLowerCase() : ''
  const title = typeof md.title === 'string' ? md.title.trim() : ''
  const parts = [lang ? languageName(lang) : '', title && title.toLowerCase() !== languageName(lang).toLowerCase() ? title : '']
  if (withCodec) {
    const codec = CODECS[s.codecparProxy?.codecId as unknown as number]
    const ch = (s.codecparProxy as unknown as { chLayout?: { nbChannels?: number } })?.chLayout?.nbChannels
    if (codec) parts.push(ch ? `${codec} ${ch === 6 ? '5.1' : ch === 8 ? '7.1' : ch === 2 ? 'estéreo' : ch === 1 ? 'mono' : `${ch} canales`}` : codec)
  }
  return parts.filter(Boolean).join(' · ') || `Pista ${i + 1}`
}

export default function Player({
  item,
  file,
  source,
  onClose,
}: {
  item: LibraryItem
  file: LibraryFile
  source: PlayerSource
  onClose: () => void
}) {
  const containerRef = useRef<HTMLDivElement>(null)
  const rootRef = useRef<HTMLDivElement>(null)
  const playerRef = useRef<AVPlayerType | null>(null)
  const [ready, setReady] = useState(false)
  const [playing, setPlaying] = useState(false)
  const [buffering, setBuffering] = useState(true)
  const [position, setPosition] = useState(0)
  const [duration, setDuration] = useState(0)
  const [error, setError] = useState<string | null>(null)
  const [stage, setStage] = useState('Cargando el reproductor…')
  const [audioTracks, setAudioTracks] = useState<Track[]>([])
  const [subtitleTracks, setSubtitleTracks] = useState<Track[]>([])
  const [currentAudio, setCurrentAudio] = useState(-1)
  const [currentSub, setCurrentSub] = useState(-1)
  const [rate, setRate] = useState(1)
  const [fill, setFill] = useState(false)
  const [delay, setDelay] = useState(() => subtitleDelay(file.id))
  const [showControls, setShowControls] = useState(true)
  const [sheet, setSheet] = useState<'subtitles' | 'options' | 'search' | null>(null)
  // Pista de audio pedida por el usuario (o la del idioma recordado) y el panel para elegirla
  const [wantAudio, setWantAudio] = useState<number | null>(null)
  const [audioPanel, setAudioPanel] = useState(false)
  const [hasStarted, setHasStarted] = useState(false)
  const [scrubbing, setScrubbing] = useState<number | null>(null)
  const [isFullscreen, setIsFullscreen] = useState(false)
  /** stream de libmedia de cada subtítulo descargado ya añadido a este reproductor. */
  const extStreams = useRef<Record<string, number>>({})
  const subRetry = useRef<ReturnType<typeof setInterval> | null>(null)
  const started = useRef(false)
  const lastTimeAt = useRef(0)
  const posRef = useRef(0)
  const durRef = useRef(0)
  const title = playbackTitle(item, file)

  // MARK: - Ciclo de vida

  const refreshTracks = useCallback(() => {
    const p = playerRef.current
    if (!p) return
    const streams = p.getStreams()
    const byType = (t: string) => streams.filter((s) => String(s.mediaType).toLowerCase() === t)
    setAudioTracks(
      byType('audio').map((s, i) => {
        const lang = (s.metadata as Record<string, unknown> | undefined)?.language
        return { id: s.id, name: trackLabel(s, i, true), lang: typeof lang === 'string' && lang !== 'und' ? lang.toLowerCase() : '' }
      }),
    )
    const extNames = new Map(Object.entries(extStreams.current).map(([subId, streamId]) => [streamId, subId]))
    const saved = useSubtitles.getState().saved[file.id] ?? []
    setSubtitleTracks(
      byType('subtitle').map((s, i) => {
        const subId = extNames.get(s.id)
        const sub = subId ? saved.find((x) => x.id === subId) : undefined
        return { id: s.id, name: sub ? `${languageName(sub.lang)} · ${sub.name}` : trackLabel(s, i, false), external: !!subId }
      }),
    )
    setCurrentAudio(p.getSelectedAudioStreamId())
    setCurrentSub(p.getSelectedSubtitleStreamId())
  }, [file.id])

  const saveProgress = useCallback(() => {
    if (durRef.current > 0 && posRef.current > 0) updateProgress(file.id, posRef.current, durRef.current)
  }, [file.id])

  useEffect(() => {
    const container = containerRef.current
    if (!container) return
    let disposed = false
    let player: AVPlayerType | null = null
    let lastSave = 0
    started.current = false
    setHasStarted(false)
    setWantAudio(null)
    extStreams.current = {}
    const run = queue.then(async () => {
      if (disposed) return
      const { default: AVPlayer, Events } = await loadLibmedia()
      if (disposed) return
      setStage('Abriendo el vídeo…')
      // iOS: el nodo de AudioWorklet no suena en Safari; se usa el de respaldo
      const p = new AVPlayer({ container, enableAudioWorklet: !isIOS() })
      player = p
      playerRef.current = p
      p.on(Events.TIME, (pts: bigint) => {
        const s = Number(pts) / 1000
        posRef.current = s
        lastTimeAt.current = Date.now()
        setPosition(s)
        setBuffering(false)
        if (Date.now() - lastSave > 10_000) {
          lastSave = Date.now()
          saveProgress()
        }
      })
      p.on(Events.ENDED, () => {
        setPlaying(false)
        saveProgress()
      })
      p.on(Events.SEEKING, () => setBuffering(true))
      p.on(Events.SEEKED, () => setBuffering(false))
      p.on(Events.ERROR, (e: Error) => {
        console.error('[libmedia] error', e)
        setError(e?.message || 'Error al reproducir')
      })
      const ext = fileExtension(file.file.path)
      await p.load(source.src, {
        ...(ext ? { ext } : {}),
        ...(source.headers ? { http: { headers: source.headers } } : {}),
      })
      if (disposed) return
      const d = Number(p.getDuration()) / 1000
      durRef.current = d
      setDuration(d)
      // Subtítulos descargados antes para este vídeo (también sin conexión)
      const subs = useSubtitles.getState()
      for (const sub of subs.saved[file.id] ?? []) await addExternal(p, sub).catch(() => undefined)
      const d0 = subtitleDelay(file.id)
      if (d0) p.setSubtitleDelay(Math.round(d0 * 1000))
      refreshTracks()
      // Si hay varias pistas de audio y una es del idioma elegido la última vez, se pide esa
      const audioLang = useLibrary.getState().audioLang
      const audios = p.getStreams().filter((s) => String(s.mediaType).toLowerCase() === 'audio')
      if (audioLang && audios.length > 1) {
        const remembered = audios.find((s) => String((s.metadata as Record<string, unknown>)?.language ?? '').toLowerCase() === audioLang)
        if (remembered) setWantAudio(remembered.id)
      }
      setReady(true)
      setStage('')
      const chosen = subs.selected[file.id]
      if (chosen && extStreams.current[chosen] !== undefined) selectSubtitle(extStreams.current[chosen])
      // Arranca solo si el audio quedó activado en el toque que abrió el reproductor
      if (audioRunning()) start()
      else setBuffering(false)
    })
    queue = run.catch((e: unknown) => {
      console.error('[libmedia] load', e)
      if (!disposed) setError(e instanceof Error ? e.message : String(e))
    })
    return () => {
      disposed = true
      playerRef.current = null
      if (subRetry.current) clearInterval(subRetry.current)
      saveProgress()
      queue = queue.then(async () => {
        if (player) await player.destroy().catch(() => {})
      })
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [source])

  /** Añade un subtítulo descargado como pista (una sola vez por reproductor). */
  async function addExternal(p: AVPlayerType, sub: SavedSubtitle): Promise<number | undefined> {
    const known = extStreams.current[sub.id]
    if (known !== undefined) return known
    const text = await subtitleText(file.id, sub.id)
    if (!text) return undefined
    const before = p.getStreams().length
    await p.loadExternalSubtitle({ source: new File([text], `${sub.id}.vtt`, { type: 'text/vtt' }), lang: sub.lang, title: sub.name })
    // loadExternalSubtitle devuelve un id interno distinto del stream: el nuevo stream es el último
    const streams = p.getStreams()
    if (streams.length <= before) return undefined
    const id = streams[streams.length - 1].id
    extStreams.current[sub.id] = id
    return id
  }

  /**
   * Activa una pista de subtítulos. libmedia no cambia de pista si aún no hay ninguna activa (antes
   * de reproducir) y al reproducir activa la suya por defecto: se reintenta hasta que quede la elegida.
   */
  function selectSubtitle(streamId: number) {
    const p = playerRef.current
    if (!p) return
    if (subRetry.current) clearInterval(subRetry.current)
    p.setSubtitleEnable(true)
    setCurrentSub(streamId)
    const apply = () => {
      const cur = p.getSelectedSubtitleStreamId()
      if (cur !== -1 && cur !== streamId) p.selectSubtitle(streamId).catch(() => {})
      return p.getSelectedSubtitleStreamId() === streamId
    }
    if (apply()) return
    const t0 = Date.now()
    subRetry.current = setInterval(() => {
      if (apply() || Date.now() - t0 > 20_000) {
        if (subRetry.current) clearInterval(subRetry.current)
        subRetry.current = null
      }
    }, 300)
  }

  function disableSubtitles() {
    if (subRetry.current) clearInterval(subRetry.current)
    playerRef.current?.setSubtitleEnable(false)
    setCurrentSub(-1)
  }

  /** Primer Play: reproduce y salta al punto donde se dejó (saltar antes de reproducir deja la imagen en negro). */
  function start() {
    const p = playerRef.current
    if (!p) return
    started.current = true
    setHasStarted(true)
    setPlaying(true)
    const saved = useLibrary.getState().progress[file.id]
    const resumeAt = saved && !isWatched(saved) && saved.position > 30 ? saved.position - 5 : 0
    p.play()
      .then(() => {
        if (resumeAt > 0) return p.seek(BigInt(Math.round(resumeAt * 1000)))
      })
      .catch((e: unknown) => setError(e instanceof Error ? e.message : String(e)))
  }

  // Aplica la pista de audio pedida. Como con los subtítulos, libmedia solo cambia de pista
  // cuando ya reproduce una: se reintenta hasta que quede la elegida.
  useEffect(() => {
    const p = playerRef.current
    if (!ready || !hasStarted || !p || wantAudio === null) return
    let busy = false
    const apply = () => {
      const cur = p.getSelectedAudioStreamId()
      if (cur === wantAudio) {
        setCurrentAudio(cur)
        return true
      }
      if (cur !== -1 && !busy) {
        busy = true
        p.selectAudio(wantAudio)
          .catch(() => {})
          .finally(() => {
            busy = false
          })
      }
      return false
    }
    if (apply()) return
    const since = Date.now()
    const retry = setInterval(() => {
      if (apply() || Date.now() - since > 20_000) clearInterval(retry)
    }, 300)
    return () => clearInterval(retry)
  }, [ready, hasStarted, wantAudio])

  /** Elige una pista de audio y recuerda su idioma para el siguiente vídeo. */
  function chooseAudio(t: Track) {
    setWantAudio(t.id)
    setAudioPanel(false)
    if (t.lang) setAudioLang(t.lang)
  }

  // MARK: - Acciones

  function togglePlay() {
    const p = playerRef.current
    if (!p || !ready) return
    if (playing) {
      setPlaying(false)
      void p.pause()
      saveProgress()
      return
    }
    // Activar el audio aquí mismo, dentro del toque y sin await antes (iOS/Safari)
    const AV = p.constructor as typeof AVPlayerType
    if (!AV.audioContext) AV.startAudioPipeline().catch(() => {})
    AV.audioContext?.resume().catch(() => {})
    if (!started.current) return start()
    setPlaying(true)
    p.resume().catch(() => {})
    p.play().catch((e: unknown) => setError(e instanceof Error ? e.message : String(e)))
  }

  function seekTo(seconds: number) {
    const p = playerRef.current
    if (!p || !ready) return
    const target = Math.max(0, Math.min(durRef.current || Infinity, seconds))
    posRef.current = target
    setPosition(target)
    if (!started.current) {
      // Sin haber empezado: se recuerda como punto de partida
      updateProgress(file.id, target, durRef.current)
      return
    }
    void p.seek(BigInt(Math.round(target * 1000)))
  }

  const seekBy = (delta: number) => seekTo(posRef.current + delta)

  function changeDelay(seconds: number) {
    const v = Math.round(Math.max(-60, Math.min(60, seconds)) * 10) / 10 // pasos de 0,1 s, ±60 s
    setDelay(v)
    setSubtitleDelay(file.id, v)
    playerRef.current?.setSubtitleDelay(Math.round(v * 1000))
  }

  function changeRate(r: number) {
    setRate(r)
    playerRef.current?.setPlaybackRate(r)
  }

  function toggleFill() {
    const next = !fill
    setFill(next)
    // RenderMode.FIT = 0, RenderMode.FILL = 1
    playerRef.current?.setRenderMode((next ? 1 : 0) as never)
  }

  async function pickSaved(sub: SavedSubtitle) {
    const p = playerRef.current
    if (!p) return
    const id = await addExternal(p, sub)
    refreshTracks()
    if (id !== undefined) selectSubtitle(id)
  }

  function toggleFullscreen() {
    const d = document as WebkitDocument
    const el = rootRef.current as (HTMLElement & { webkitRequestFullscreen?: () => void }) | null
    if (fullscreenElement()) {
      if (d.exitFullscreen) void d.exitFullscreen().catch(() => {})
      else d.webkitExitFullscreen?.()
    } else if (el?.requestFullscreen) void el.requestFullscreen().catch(() => {})
    else el?.webkitRequestFullscreen?.()
  }

  useEffect(() => {
    const onFs = () => setIsFullscreen(!!fullscreenElement())
    document.addEventListener('fullscreenchange', onFs)
    document.addEventListener('webkitfullscreenchange', onFs)
    return () => {
      document.removeEventListener('fullscreenchange', onFs)
      document.removeEventListener('webkitfullscreenchange', onFs)
    }
  }, [])

  // MARK: - Efectos

  // El canvas sigue el tamaño del contenedor (al cargar, girar el móvil o cambiar la ventana)
  useEffect(() => {
    const el = containerRef.current
    if (!el || !ready) return
    const fit = () => {
      if (el.clientWidth && el.clientHeight) playerRef.current?.resize(el.clientWidth, el.clientHeight)
    }
    fit()
    const ro = new ResizeObserver(fit)
    ro.observe(el)
    return () => ro.disconnect()
  }, [ready])

  // Indicador de carga: reproduciendo pero sin avanzar el tiempo
  useEffect(() => {
    if (!playing) return
    const t = setInterval(() => {
      if (Date.now() - lastTimeAt.current > 1200) setBuffering(true)
    }, 500)
    return () => clearInterval(t)
  }, [playing])

  // Las pistas cambian al reproducir (libmedia activa la de subtítulos por defecto): se refrescan
  useEffect(() => {
    if (!ready) return
    const t = setInterval(refreshTracks, 3000)
    return () => clearInterval(t)
  }, [ready, refreshTracks])

  // La pantalla no se apaga mientras se reproduce (Safari suelta el bloqueo al ocultar la app)
  useEffect(() => {
    if (!playing || !('wakeLock' in navigator)) return
    let sentinel: WakeLockSentinel | null = null
    let active = true
    const request = () =>
      navigator.wakeLock
        .request('screen')
        .then((l) => {
          if (active) sentinel = l
          else void l.release()
        })
        .catch(() => {})
    const onVisible = () => document.visibilityState === 'visible' && request()
    void request()
    document.addEventListener('visibilitychange', onVisible)
    return () => {
      active = false
      document.removeEventListener('visibilitychange', onVisible)
      void sentinel?.release().catch(() => {})
    }
  }, [playing])

  // Al ocultar la app se guarda el punto
  useEffect(() => {
    const onHide = () => document.visibilityState === 'hidden' && saveProgress()
    document.addEventListener('visibilitychange', onHide)
    return () => document.removeEventListener('visibilitychange', onHide)
  }, [saveProgress])

  // Controles en la pantalla de bloqueo / auriculares
  useEffect(() => {
    if (!('mediaSession' in navigator)) return
    navigator.mediaSession.metadata = new MediaMetadata({
      title,
      artwork: item.meta?.poster ? [{ src: item.meta.poster }] : [],
    })
    return () => {
      navigator.mediaSession.metadata = null
    }
  }, [title, item.meta?.poster])

  // Los controles se ocultan solos a los 4 s mientras se reproduce
  useEffect(() => {
    if (!showControls || !playing || sheet || audioPanel || scrubbing !== null) return
    const t = setTimeout(() => setShowControls(false), 4000)
    return () => clearTimeout(t)
  }, [showControls, playing, sheet, audioPanel, scrubbing])

  // Teclado (ordenador): espacio, flechas y Escape
  const keyRef = useRef<(e: KeyboardEvent) => void>(() => {})
  keyRef.current = (e: KeyboardEvent) => {
    if (sheet || (e.target as HTMLElement)?.tagName === 'INPUT') return
    if (e.key === ' ' || e.key === 'k') togglePlay()
    else if (e.key === 'ArrowLeft') seekBy(-10)
    else if (e.key === 'ArrowRight') seekBy(10)
    else if (e.key === 'Escape' && !fullscreenElement()) onClose()
    else if (e.key === 'f') toggleFullscreen()
    else return
    e.preventDefault()
    setShowControls(true)
  }
  useEffect(() => {
    const h = (e: KeyboardEvent) => keyRef.current(e)
    addEventListener('keydown', h)
    return () => removeEventListener('keydown', h)
  }, [])

  // MARK: - Toques: uno muestra/oculta los controles, dos seguidos saltan ±10 s

  const lastTap = useRef<{ at: number; side: 'left' | 'right' } | null>(null)
  const singleTap = useRef<ReturnType<typeof setTimeout> | null>(null)
  const [flash, setFlash] = useState<{ side: 'left' | 'right'; key: number } | null>(null)

  function onSurfaceTap(e: React.PointerEvent<HTMLDivElement>) {
    if (e.pointerType === 'mouse' && e.button !== 0) return
    // Con el panel de audio abierto, tocar fuera solo lo cierra
    if (audioPanel) return setAudioPanel(false)
    const rect = e.currentTarget.getBoundingClientRect()
    const side = e.clientX - rect.left < rect.width / 2 ? 'left' : 'right'
    const now = Date.now()
    const prev = lastTap.current
    if (prev && prev.side === side && now - prev.at < 300) {
      if (singleTap.current) clearTimeout(singleTap.current)
      lastTap.current = null
      seekBy(side === 'left' ? -10 : 10)
      setFlash({ side, key: now })
      setTimeout(() => setFlash((f) => (f?.key === now ? null : f)), 600)
      return
    }
    lastTap.current = { at: now, side }
    if (singleTap.current) clearTimeout(singleTap.current)
    singleTap.current = setTimeout(() => setShowControls((v) => !v), 260)
  }

  // MARK: - Vista

  const shown = scrubbing ?? position
  const pct = duration ? Math.min(100, (shown / duration) * 100) : 0
  const controlsVisible = showControls || !ready || !!error || !playing

  return (
    <div ref={rootRef} className="to-screen-bottom fixed inset-0 z-50 touch-manipulation overflow-hidden bg-black text-white select-none">
      <div ref={containerRef} className="absolute inset-0" />
      <div className="absolute inset-0 z-[1]" onPointerUp={onSurfaceTap} />

      {flash ? (
        <div
          className={cn(
            'pointer-events-none absolute top-1/2 z-[2] -translate-y-1/2 rounded-full bg-black/60 px-4 py-2 text-sm font-semibold',
            flash.side === 'left' ? 'left-10' : 'right-10',
          )}
        >
          {flash.side === 'left' ? '−10 s' : '+10 s'}
        </div>
      ) : null}

      {(buffering || !ready) && !error ? (
        <div className="pointer-events-none absolute inset-0 z-[2] flex flex-col items-center justify-center gap-3">
          <Spinner className="size-10 text-white" />
          {stage ? <p className="text-sm text-zinc-300">{stage}</p> : null}
        </div>
      ) : null}

      {error ? (
        <div className="absolute inset-0 z-[4] flex flex-col items-center justify-center gap-4 bg-black/85 p-8 text-center">
          <TriangleAlert className="size-10" />
          <p className="max-w-md break-words">
            {source.isLocal ? 'No se pudo reproducir la descarga' : 'Error al reproducir. Comprueba la conexión con el servidor WebDAV.'}
            <span className="mt-2 block text-sm text-zinc-400">{error}</span>
          </p>
          <button onClick={onClose} className="rounded-xl bg-accent px-5 py-2.5 font-semibold text-white">
            Cerrar
          </button>
        </div>
      ) : null}

      {/* Controles: la capa no captura toques en el vacío (pasan a la superficie del vídeo) */}
      <div
        inert={!controlsVisible}
        className={cn(
          'pointer-events-none absolute inset-0 z-[3] flex flex-col bg-[linear-gradient(to_bottom,#000b,transparent_25%,transparent_70%,#000b)] transition-opacity duration-200',
          controlsVisible ? 'opacity-100' : 'opacity-0',
        )}
      >
        <div className="flex items-center gap-3 px-[max(1.25rem,env(safe-area-inset-left),env(safe-area-inset-right))] pt-[calc(env(safe-area-inset-top)+0.75rem)]">
          <CircleButton label="Cerrar" onClick={onClose}>
            <X className="size-5" />
          </CircleButton>
          <div className="min-w-0 flex-1">
            <p className="truncate font-semibold">{title}</p>
            {source.isLocal ? (
              <p className="flex items-center gap-1 text-xs text-green-400">
                <ArrowDownCircle className="size-3.5" /> Descargado
              </p>
            ) : null}
          </div>
          {audioTracks.length > 1 ? (
            <CircleButton label="Audio" onClick={() => setAudioPanel((v) => !v)} disabled={!ready}>
              <AudioLines className="size-5" />
            </CircleButton>
          ) : null}
          <CircleButton
            label="Subtítulos"
            onClick={() => {
              setAudioPanel(false)
              setSheet('subtitles')
            }}
            disabled={!ready}
          >
            <Captions className="size-5" />
          </CircleButton>
          <CircleButton label="Opciones" onClick={() => setSheet('options')} disabled={!ready}>
            <Settings2 className="size-5" />
          </CircleButton>
          {fullscreenSupported() ? (
            <CircleButton label={isFullscreen ? 'Salir de pantalla completa' : 'Pantalla completa'} onClick={toggleFullscreen}>
              {isFullscreen ? <Minimize className="size-5" /> : <Maximize className="size-5" />}
            </CircleButton>
          ) : null}
        </div>

        <div className="flex flex-1 items-center justify-center gap-10">
          <CircleButton label="Retroceder 10 segundos" size="size-16" onClick={() => seekBy(-10)} disabled={!ready}>
            <SkipIcon back seconds={10} />
          </CircleButton>
          <CircleButton label={playing ? 'Pausa' : 'Reproducir'} size="size-21" onClick={togglePlay} disabled={!ready}>
            {playing ? <Pause className="size-9 fill-current" /> : <Play className="size-9 translate-x-0.5 fill-current" />}
          </CircleButton>
          <CircleButton label="Avanzar 30 segundos" size="size-16" onClick={() => seekBy(30)} disabled={!ready}>
            <SkipIcon seconds={30} />
          </CircleButton>
        </div>

        <div className="pointer-events-auto px-[max(1.25rem,env(safe-area-inset-left),env(safe-area-inset-right))] pb-[calc(env(safe-area-inset-bottom)+1rem)]">
          <input
            type="range"
            className="seek w-full"
            style={{ ['--pct' as string]: `${pct}%` }}
            min={0}
            max={duration || 0}
            step={1}
            value={shown}
            disabled={!ready || !duration}
            aria-label="Posición"
            onChange={(e) => setScrubbing(Number(e.target.value))}
            onPointerUp={(e) => {
              seekTo(Number((e.target as HTMLInputElement).value))
              setScrubbing(null)
            }}
            onKeyUp={(e) => {
              seekTo(Number((e.target as HTMLInputElement).value))
              setScrubbing(null)
            }}
          />
          <div className="flex items-center justify-between text-xs tabular-nums text-zinc-200">
            <span>{formatTime(shown)}</span>
            <span>-{formatTime(Math.max(0, duration - shown))}</span>
          </div>
        </div>
      </div>

      {audioPanel && controlsVisible ? (
        <div className="absolute top-0 right-0 z-[5] px-[max(1.25rem,env(safe-area-inset-left),env(safe-area-inset-right))] pt-[calc(env(safe-area-inset-top)+0.75rem)]">
          <div className="mt-14 w-72 max-w-[80vw] rounded-2xl bg-zinc-900/95 p-2 text-sm text-zinc-100 shadow-xl backdrop-blur">
            <p className="px-2 pt-1 pb-1 text-xs font-semibold text-zinc-400">Audio</p>
            <ul className="max-h-56 overflow-y-auto">
              {audioTracks.map((t) => {
                const active = t.id === (wantAudio ?? currentAudio)
                return (
                  <li key={t.id}>
                    <button
                      onClick={() => chooseAudio(t)}
                      aria-pressed={active}
                      className={cn('flex w-full items-center gap-2 rounded-lg px-2 py-2.5 text-left active:bg-white/10', active && 'text-accent')}
                    >
                      <span className="w-4 shrink-0">{active ? <Check className="size-4" /> : null}</span>
                      <span className="min-w-0 break-words">{t.name}</span>
                    </button>
                  </li>
                )
              })}
            </ul>
            {!hasStarted ? <p className="px-2 pt-1 text-xs text-zinc-500">Se aplica al empezar a reproducir.</p> : null}
          </div>
        </div>
      ) : null}

      {sheet === 'subtitles' ? (
        <TracksSheet
          kind="subtitles"
          tracks={subtitleTracks}
          current={currentSub}
          delay={delay}
          onDelay={changeDelay}
          onSearch={() => setSheet('search')}
          onPick={(id) => (id < 0 ? disableSubtitles() : selectSubtitle(id))}
          onClose={() => setSheet(null)}
        />
      ) : sheet === 'options' ? (
        <OptionsSheet rate={rate} onRate={changeRate} fill={fill} onFill={toggleFill} onClose={() => setSheet(null)} />
      ) : sheet === 'search' ? (
        <SubtitleSearchSheet
          item={item}
          file={file}
          onPick={(sub) => {
            void pickSaved(sub)
            setSheet(null)
          }}
          onClose={() => setSheet(null)}
        />
      ) : null}
    </div>
  )
}

function CircleButton({
  label,
  onClick,
  children,
  size = 'size-11',
  disabled,
}: {
  label: string
  onClick: () => void
  children: React.ReactNode
  size?: string
  disabled?: boolean
}) {
  return (
    <button
      onClick={onClick}
      disabled={disabled}
      aria-label={label}
      title={label}
      className={cn(
        'pointer-events-auto flex shrink-0 items-center justify-center rounded-full bg-white/15 backdrop-blur-md active:bg-white/30 disabled:opacity-40',
        size,
      )}
    >
      {children}
    </button>
  )
}

function SkipIcon({ back, seconds }: { back?: boolean; seconds: number }) {
  const Icon = back ? RotateCcw : RotateCw
  return (
    <span className="relative flex items-center justify-center">
      <Icon className="size-9 stroke-[1.5]" />
      <span className="absolute pt-0.5 text-[10px] font-bold">{seconds}</span>
    </span>
  )
}

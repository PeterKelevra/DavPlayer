// Ficha de película o serie. Equivalente a App/Sources/Views/DetailView.swift.
import { useEffect, useMemo, useState } from 'react'
import { useNavigate, useParams } from 'react-router'
import {
  ArrowDownCircle,
  ChevronDown,
  ChevronLeft,
  CircleAlert,
  CircleHelp,
  Copy,
  Ellipsis,
  ExternalLink,
  Eye,
  EyeOff,
  FolderSearch,
  Pause,
  Play,
  RotateCw,
  WandSparkles,
} from 'lucide-react'
import { displayName, displayYear, episodeMeta, fileName, type LibraryFile, type LibraryItem } from '../core/models'
import { formatBytes, genreName, vlcURL } from '../core/misc'
import { isWatched, markWatched, progressFraction, streamURL, useLibrary } from '../store/library'
import { download, downloadFraction, pause, resume, useDownloads } from '../offline/downloads'
import { loadLibmedia } from '../player/libmedia'
import { usePlay } from '../player/usePlay'
import { Button, Img, ProgressBar, RatingBadge, Ring, Row, Section, Sheet, cn, toast } from '../components/ui'
import MatchEditor from './MatchEditor'
import { itemPath } from '../components/posters'

export default function DetailPage() {
  const { id = '' } = useParams()
  const itemID = decodeURIComponent(id)
  const items = useLibrary((s) => s.items)
  const navigate = useNavigate()
  // Fichero de referencia: si el elemento cambia de id al reidentificarlo, la ficha lo sigue.
  const [anchor, setAnchor] = useState<string | undefined>()
  const item = useMemo(
    () => items.find((i) => i.id === itemID) ?? (anchor ? items.find((i) => i.files.some((f) => f.id === anchor)) : undefined),
    [items, itemID, anchor],
  )
  const [editor, setEditor] = useState<LibraryFile[] | 'all' | null>(null)
  // true cuando la imagen de cabecera ya ha salido de la pantalla
  const [scrolled, setScrolled] = useState(false)
  useEffect(() => {
    const onScroll = () => setScrolled(scrollY > 260)
    onScroll()
    addEventListener('scroll', onScroll, { passive: true })
    return () => removeEventListener('scroll', onScroll)
  }, [])
  const [menu, setMenu] = useState(false)

  useEffect(() => {
    if (!anchor && item) setAnchor(item.files[0]?.id)
  }, [item, anchor])

  // libmedia se descarga ya, para que al pulsar Reproducir el vídeo arranque en el mismo toque
  useEffect(() => {
    void loadLibmedia().catch(() => {})
  }, [])

  if (!item) {
    return (
      <div className="pt-safe">
        <BackButton />
        <p className="p-8 text-center text-zinc-400">No disponible</p>
      </div>
    )
  }

  const meta = item.meta
  const rating = Number(meta?.imdbRating)
  return (
    <div className="pb-8">
      {/* Volver y opciones: fijos arriba, flotando sobre la imagen y el contenido al hacer scroll */}
      <div
        className={cn(
          'pt-safe pointer-events-none fixed inset-x-0 top-0 z-30 flex items-center gap-2 pb-1 transition-colors duration-200 px-[max(0.5rem,env(safe-area-inset-left),env(safe-area-inset-right))]',
          // Pasada la imagen aparece una barra (como en iOS) para que el contenido no quede bajo la barra de estado
          scrolled ? 'border-b border-white/10 bg-black/95 backdrop-blur-xl' : 'border-b border-transparent',
        )}
      >
        <BackButton />
        <p className={cn('min-w-0 flex-1 truncate text-center text-[17px] font-semibold transition-opacity', scrolled ? 'opacity-100' : 'opacity-0')}>
          {displayName(item)}
        </p>
        <button
          onClick={() => setMenu(true)}
          className="pointer-events-auto mt-1 flex size-10 items-center justify-center rounded-full bg-black/50 backdrop-blur active:bg-black/70"
          aria-label="Más opciones"
        >
          <Ellipsis className="size-5" />
        </button>
      </div>
      <div className="relative h-[340px] overflow-hidden bg-zinc-900">
        <Img src={meta?.background ?? meta?.poster} className="absolute inset-0 size-full object-cover" />
        <div className="absolute inset-0 bg-gradient-to-b from-black/40 via-transparent to-black" />
        <div className="absolute inset-x-0 bottom-0 space-y-1.5 p-4">
          <div className="flex items-end gap-3">
            {meta?.logo ? (
              <Img
                src={meta.logo}
                alt={displayName(item)}
                className="max-h-20 max-w-[240px] object-contain object-left"
                fallback={<h1 className="text-3xl font-bold">{displayName(item)}</h1>}
              />
            ) : (
              <h1 className="text-3xl leading-tight font-bold">{displayName(item)}</h1>
            )}
            {rating > 0 ? (
              <span className="mb-1 rounded-full bg-black/50 px-2 py-1">
                <RatingBadge value={rating} large />
              </span>
            ) : null}
          </div>
          <p className="flex gap-2 text-xs text-zinc-400">
            {displayYear(item) ? <span>{displayYear(item)}</span> : null}
            {meta?.runtime ? <span>{meta.runtime}</span> : null}
          </p>
          {meta?.genres.length ? <p className="text-xs text-zinc-400">{meta.genres.slice(0, 3).map(genreName).join(' · ')}</p> : null}
          {item.override ? (
            <p className="flex items-center gap-1 text-[11px] text-orange-400">
              <WandSparkles className="size-3" /> Identificación manual
            </p>
          ) : !meta ? (
            <button onClick={() => setEditor('all')} className="flex items-center gap-1 text-xs text-orange-400">
              <CircleHelp className="size-3.5" /> Sin identificar · Editar
            </button>
          ) : null}
        </div>
      </div>

      <div className="space-y-4 px-4 pt-2">
        {item.kind === 'movie'
          ? item.files.map((f) => (
              <FileActions key={f.id} item={item} file={f} showFileName={item.files.length > 1} onIdentify={() => setEditor([f])} />
            ))
          : null}
        {meta?.description ? <p className="text-[15px] leading-snug">{meta.description}</p> : null}
        {meta?.cast.length ? <p className="text-xs text-zinc-400">Reparto: {meta.cast.slice(0, 6).join(', ')}</p> : null}
        {item.kind === 'series' ? <Seasons item={item} onIdentify={(f) => setEditor([f])} /> : null}
      </div>

      {menu ? (
        <Sheet title={displayName(item)} onClose={() => setMenu(false)}>
          <div className="py-2">
            <Section>
              <Row
                onClick={() => {
                  setMenu(false)
                  setEditor('all')
                }}
                trailing={<WandSparkles className="size-5 text-accent" />}
              >
                Editar identificación
              </Row>
              {meta?.imdbID ? (
                <Row
                  onClick={() => {
                    setMenu(false)
                    open(`https://www.imdb.com/title/${meta.imdbID}/`, '_blank', 'noopener')
                  }}
                  trailing={<ExternalLink className="size-5 text-accent" />}
                >
                  Ver en IMDb
                </Row>
              ) : null}
            </Section>
          </div>
        </Sheet>
      ) : null}

      {editor ? (
        <MatchEditor
          item={item}
          initialFiles={editor === 'all' ? undefined : editor}
          onClose={() => setEditor(null)}
          onSaved={(newID) => {
            if (newID && newID !== item.id) navigate(itemPath({ id: newID } as LibraryItem), { replace: true })
          }}
        />
      ) : null}
    </div>
  )
}

function BackButton() {
  const navigate = useNavigate()
  return (
    <button
      onClick={() => (history.state?.idx > 0 ? navigate(-1) : navigate('/'))}
      className="pointer-events-auto mt-1 flex size-10 items-center justify-center rounded-full bg-black/50 backdrop-blur active:bg-black/70"
      aria-label="Atrás"
    >
      <ChevronLeft className="size-6" />
    </button>
  )
}

// MARK: - Series

function Seasons({ item, onIdentify }: { item: LibraryItem; onIdentify: (f: LibraryFile) => void }) {
  const available = useMemo(() => [...new Set(item.files.map((f) => f.season ?? 1))].sort((a, b) => a - b), [item])
  const [selected, setSelected] = useState<number | undefined>()
  const season = selected !== undefined && available.includes(selected) ? selected : (available[0] ?? 1)
  const files = item.files.filter((f) => (f.season ?? 1) === season)
  return (
    <div className="space-y-3">
      {available.length > 1 ? (
        <label className="relative inline-flex items-center gap-1 font-semibold text-accent">
          <select
            value={season}
            onChange={(e) => setSelected(Number(e.target.value))}
            className="appearance-none bg-transparent pr-5 text-[17px] outline-none"
            aria-label="Temporada"
          >
            {available.map((s) => (
              <option key={s} value={s}>
                Temporada {s}
              </option>
            ))}
          </select>
          <ChevronDown className="pointer-events-none absolute right-0 size-4" />
        </label>
      ) : (
        <h2 className="text-[17px] font-semibold">Temporada {season}</h2>
      )}
      <SeasonDownloadButton item={item} files={files} />
      <div className="divide-y divide-white/10">
        {episodeGroups(files).map((group) => (
          <EpisodeRow key={group[0].id} item={item} files={group} onIdentify={onIdentify} />
        ))}
      </div>
    </div>
  )
}

/** Agrupa los ficheros del mismo episodio (varias versiones): vienen ordenados por temporada y episodio. */
function episodeGroups(files: LibraryFile[]): LibraryFile[][] {
  const groups: LibraryFile[][] = []
  for (const f of files) {
    const last = groups.at(-1)?.[0]
    if (last && f.episode !== undefined && last.episode === f.episode && (last.season ?? 1) === (f.season ?? 1)) groups.at(-1)!.push(f)
    else groups.push([f])
  }
  return groups
}

/**
 * Un episodio: miniatura, título y sinopsis una sola vez y, debajo, una fila por fichero (versión)
 * con Reproducir, calidad, tamaño, descargar y el menú.
 */
function EpisodeRow({ item, files, onIdentify }: { item: LibraryItem; files: LibraryFile[]; onIdentify: (f: LibraryFile) => void }) {
  const file = files[0]
  // Con varias versiones, la barra de la miniatura es la de la vista más recientemente
  const progress = useLibrary((s) =>
    files.map((f) => s.progress[f.id]).filter(Boolean).sort((a, b) => b!.updatedAt - a!.updatedAt)[0],
  )
  const meta = episodeMeta(item, file)
  return (
    <div className="space-y-2 py-3">
      <div className="flex gap-3">
        <div className="relative h-[79px] w-[140px] shrink-0 overflow-hidden rounded-md bg-zinc-800">
          <Img src={meta?.thumbnail} className="absolute inset-0 size-full object-cover" />
          {progress && progressFraction(progress) > 0.02 ? (
            <ProgressBar
              value={progressFraction(progress)}
              color={isWatched(progress) ? 'bg-green-500' : 'bg-accent'}
              className="absolute inset-x-1 bottom-1"
            />
          ) : null}
        </div>
        <div className="min-w-0 flex-1">
          <p className="line-clamp-2 text-[15px] font-semibold">
            {file.episode ?? 0}. {meta?.name ?? fileName(file.file)}
          </p>
          {files.length > 1 ? <p className="text-xs text-zinc-500">{files.length} versiones</p> : null}
          {meta?.overview ? <p className="mt-1 line-clamp-3 text-xs text-zinc-400">{meta.overview}</p> : null}
        </div>
      </div>
      {files.map((f) => (
        <FileActions key={f.id} item={item} file={f} compact onIdentify={() => onIdentify(f)} />
      ))}
    </div>
  )
}

function SeasonDownloadButton({ item, files }: { item: LibraryItem; files: LibraryFile[] }) {
  const records = useDownloads((s) => s.records)
  const pending = files.filter((f) => !records[f.id])
  if (!pending.length) return null
  return (
    <Button
      onClick={() => {
        for (const f of pending) download(f, item).catch((e: unknown) => toast(e instanceof Error ? e.message : String(e), 'error'))
      }}
    >
      <ArrowDownCircle className="size-5" /> Descargar temporada ({pending.length})
    </Button>
  )
}

// MARK: - Acciones de un fichero

/** Reproducir, descargar y el menú (VLC, copiar enlace, identificar, visto) de un fichero. */
function FileActions({
  item,
  file,
  showFileName = false,
  compact = false,
  onIdentify,
}: {
  item: LibraryItem
  file: LibraryFile
  showFileName?: boolean
  compact?: boolean
  onIdentify: () => void
}) {
  const progress = useLibrary((s) => s.progress[file.id])
  const play = usePlay()
  const [menu, setMenu] = useState(false)
  const resumable = progress && !isWatched(progress) && progress.position > 30
  const remaining = resumable && progress.duration > 0 ? Math.floor((progress.duration - progress.position) / 60) : undefined

  const info = (
    <span className="flex shrink-0 items-center gap-1.5 text-[11px] text-zinc-400">
      {file.quality ? <span className="rounded border border-zinc-500 px-1 py-px font-bold">{file.quality}</span> : null}
      {file.file.size ? <span>{formatBytes(file.file.size)}</span> : null}
    </span>
  )
  const playButton = (
    <button
      onClick={() => play(file.id)}
      className={cn(
        'inline-flex items-center justify-center gap-1.5 rounded-xl bg-accent font-semibold text-white active:brightness-90',
        compact ? 'h-8 shrink-0 px-3 text-sm' : 'h-12 w-full text-[17px]',
      )}
    >
      <Play className={cn('fill-current', compact ? 'size-3.5' : 'size-4.5')} />
      {/* «Continuar» y «Reproducir» con el mismo ancho: se reserva el de la palabra más larga */}
      <span className="grid text-left">
        <span className="invisible col-start-1 row-start-1">Reproducir</span>
        <span className="col-start-1 row-start-1">{resumable ? 'Continuar' : 'Reproducir'}</span>
      </span>
    </button>
  )
  const more = (
    <button onClick={() => setMenu(true)} className="shrink-0 p-1 text-accent" aria-label="Más acciones">
      <Ellipsis className={compact ? 'size-5' : 'size-6'} />
    </button>
  )

  return (
    <div className="space-y-2">
      {showFileName ? <p className="truncate text-[11px] text-zinc-500">{fileName(file.file)}</p> : null}
      {compact ? (
        <div className="flex items-center gap-3">
          {playButton}
          {info}
          <span className="flex-1" />
          <DownloadButton item={item} file={file} />
          {more}
        </div>
      ) : (
        <>
          {playButton}
          {remaining !== undefined ? (
            <p className="text-xs text-zinc-400">
              {remaining >= 60 ? `Quedan ${Math.floor(remaining / 60)} h ${remaining % 60} min` : `Quedan ${remaining} min`}
            </p>
          ) : null}
          <div className="flex items-center gap-4">
            <DownloadButton item={item} file={file} large />
            {more}
            <span className="flex-1" />
            {info}
          </div>
        </>
      )}
      {menu ? <FileMenu file={file} onIdentify={onIdentify} onClose={() => setMenu(false)} /> : null}
    </div>
  )
}

function FileMenu({ file, onIdentify, onClose }: { file: LibraryFile; onIdentify: () => void; onClose: () => void }) {
  const watched = useLibrary((s) => isWatched(s.progress[file.id]))
  const stream = streamURL(file.file)
  const act = (fn: () => void) => () => {
    fn()
    onClose()
  }
  return (
    <Sheet title={fileName(file.file)} onClose={onClose}>
      <div className="py-2">
        <Section>
          {stream ? (
            <>
              <Row onClick={act(() => (location.href = vlcURL(stream)))} trailing={<Play className="size-5 text-accent" />}>
                Abrir en VLC
              </Row>
              <Row
                onClick={act(() => {
                  void navigator.clipboard?.writeText(stream).then(
                    () => toast('Enlace copiado'),
                    () => toast('No se pudo copiar el enlace', 'error'),
                  )
                })}
                trailing={<Copy className="size-5 text-accent" />}
              >
                Copiar enlace
              </Row>
            </>
          ) : null}
          <Row onClick={act(onIdentify)} trailing={<WandSparkles className="size-5 text-accent" />}>
            Identificar este archivo…
          </Row>
        </Section>
        <Section>
          <Row
            onClick={act(() => markWatched(file.id, !watched))}
            trailing={watched ? <EyeOff className="size-5 text-accent" /> : <Eye className="size-5 text-accent" />}
          >
            {watched ? 'Marcar como no visto' : 'Marcar como visto'}
          </Row>
        </Section>
        <p className="flex items-start gap-2 px-7 pt-1 text-xs break-all text-zinc-500">
          <FolderSearch className="size-4 shrink-0" /> {file.file.path}
        </p>
      </div>
    </Sheet>
  )
}

function DownloadButton({ item, file, large }: { item: LibraryItem; file: LibraryFile; large?: boolean }) {
  const record = useDownloads((s) => s.records[file.id])
  const size = large ? 'size-7' : 'size-6'
  const cls = 'flex size-8 shrink-0 items-center justify-center active:opacity-60'
  switch (record?.state) {
    case 'completed':
      return (
        <span className={cn(cls, 'text-green-400')} aria-label="Descargado">
          <ArrowDownCircle className={size} />
        </span>
      )
    case 'downloading':
    case 'queued':
      return (
        <button onClick={() => pause(file.id)} className={cn(cls, 'text-accent')} aria-label="Pausar descarga">
          <Ring value={downloadFraction(record)} size={large ? 28 : 24}>
            <Pause className="size-2.5 fill-current" />
          </Ring>
        </button>
      )
    case 'paused':
    case 'failed':
      return (
        <button
          onClick={() => resume(file.id)}
          className={cn(cls, 'text-orange-400')}
          aria-label={record.state === 'failed' ? 'Reintentar descarga' : 'Reanudar descarga'}
          title={record.errorMessage}
        >
          {record.state === 'failed' ? <CircleAlert className={size} /> : <RotateCw className={size} />}
        </button>
      )
    default:
      return (
        <button
          onClick={() => download(file, item).catch((e: unknown) => toast(e instanceof Error ? e.message : String(e), 'error'))}
          className={cn(cls, 'text-accent')}
          aria-label="Descargar"
        >
          <ArrowDownCircle className={cn(size, 'stroke-[1.5]')} />
        </button>
      )
  }
}

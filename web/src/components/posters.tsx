import { Link } from 'react-router'
import { ArrowDownCircle, CircleDashed, X } from 'lucide-react'
import { displayName, displayYear, episodeMeta, type LibraryFile, type LibraryItem } from '../core/models'
import { downloadBadge, useDownloads } from '../offline/downloads'
import { isWatched, markWatched, progressFraction, useLibrary } from '../store/library'
import { Img, ProgressBar, RatingBadge, cn } from './ui'
import { usePlay } from '../player/usePlay'
import { useRowScrollMemory } from './scrollMemory'

export const itemPath = (item: LibraryItem) => `/item/${encodeURIComponent(item.id)}`

/** Carátula con icono de descargado, barra de progreso, título y valoración. */
export function PosterCard({ item, className }: { item: LibraryItem; className?: string }) {
  const badge = useDownloads((s) => downloadBadge(s.records, item))
  const firstFile = item.kind === 'movie' ? item.files[0] : undefined
  const progress = useLibrary((s) => (firstFile ? s.progress[firstFile.id] : undefined))
  const rating = Number(item.meta?.imdbRating)
  const name = displayName(item)
  return (
    <Link to={itemPath(item)} className={cn('block active:opacity-70', className)}>
      <div className="relative aspect-[2/3] overflow-hidden rounded-lg bg-gradient-to-b from-zinc-700/60 to-zinc-800/40">
        <Img
          src={item.meta?.poster}
          alt={name}
          className="absolute inset-0 size-full object-cover"
          fallback={<span className="absolute inset-0 flex items-center justify-center p-2 text-center text-xs font-semibold">{name}</span>}
        />
        {badge !== undefined ? (
          <span
            className={cn('absolute top-1.5 right-1.5 rounded-full bg-black/60 p-0.5', badge ? 'text-green-400' : 'text-orange-400')}
            aria-label={badge ? 'Descargado' : 'Descargado parcialmente'}
          >
            {badge ? <ArrowDownCircle className="size-5" /> : <CircleDashed className="size-5" />}
          </span>
        ) : null}
        {progress && progressFraction(progress) > 0.02 ? (
          <ProgressBar
            value={progressFraction(progress)}
            color={isWatched(progress) ? 'bg-green-500' : 'bg-accent'}
            className="absolute inset-x-1 bottom-1"
          />
        ) : null}
      </div>
      <div className="mt-1 flex items-baseline gap-1">
        <span className="min-w-0 flex-1 truncate text-xs">{name}</span>
        {rating > 0 ? <RatingBadge value={rating} /> : null}
      </div>
      {displayYear(item) ? <div className="text-[11px] text-zinc-500">{displayYear(item)}</div> : null}
    </Link>
  )
}

export function PosterGrid({ items }: { items: LibraryItem[] }) {
  return (
    <div className="grid grid-cols-[repeat(auto-fill,minmax(105px,1fr))] gap-x-3 gap-y-4 px-4 py-3">
      {items.map((item) => (
        <PosterCard key={item.id} item={item} />
      ))}
    </div>
  )
}

/** Fila de carátulas con scroll horizontal. Con `memoryKey`, al volver a la pantalla sigue donde estaba. */
export function HorizontalRow({ children, memoryKey }: { children: React.ReactNode; memoryKey?: string }) {
  const ref = useRowScrollMemory<HTMLDivElement>(memoryKey)
  return <div ref={ref} className="no-scrollbar flex snap-x scroll-px-4 gap-3 overflow-x-auto px-4 pb-1 after:w-1 after:shrink-0 after:content-[''] [&>*]:shrink-0 [&>*]:snap-start">{children}</div>
}

/** Tarjeta de "Continuar viendo": miniatura del episodio (o fondo), progreso y título. */
export function ContinueCard({ item, file }: { item: LibraryItem; file: LibraryFile }) {
  const progress = useLibrary((s) => s.progress[file.id])
  const play = usePlay()
  const thumb = episodeMeta(item, file)?.thumbnail ?? item.meta?.background ?? item.meta?.poster
  return (
    <div className="relative w-[220px]">
      <button onClick={() => play(file.id)} className="w-full text-left active:opacity-70">
        <div className="relative h-[124px] overflow-hidden rounded-lg bg-zinc-800">
          <Img src={thumb} className="absolute inset-0 size-full object-cover" />
          {progress ? <ProgressBar value={progressFraction(progress)} className="absolute inset-x-1.5 bottom-1.5" /> : null}
        </div>
        <div className="mt-1 truncate text-xs font-semibold">{displayName(item)}</div>
        {file.episode !== undefined ? (
          <div className="text-[11px] text-zinc-500">
            T{file.season ?? 1} · E{file.episode}
          </div>
        ) : null}
      </button>
      {/* Quitar de la fila: se borra el punto guardado (queda como sin ver) */}
      <button
        onClick={() => markWatched(file.id, false)}
        aria-label={`Quitar ${displayName(item)} de Continuar viendo`}
        title="Quitar de Continuar viendo"
        className="absolute top-1 right-1 flex size-7 items-center justify-center rounded-full bg-black/60 text-zinc-100 active:bg-black/80"
      >
        <X className="size-3.5" />
      </button>
    </div>
  )
}

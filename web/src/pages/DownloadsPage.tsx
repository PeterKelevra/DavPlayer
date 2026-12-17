// Descargas en el dispositivo. Equivalente a App/Sources/Views/DownloadsView.swift.
import { useEffect, useMemo, useState } from 'react'
import { ArrowDownCircle, CircleCheck, CirclePause, CirclePlay, RotateCw, Trash2, TriangleAlert } from 'lucide-react'
import { formatBytes } from '../core/misc'
import { downloadFraction, freeBytes, offlineSupported, pause, remove, resume, usedBytes, useDownloads, type DownloadRecord } from '../offline/downloads'
import { useLibrary } from '../store/library'
import { usePlay } from '../player/usePlay'
import { Empty, Img, ProgressBar, ScreenHeader, Section, cn } from '../components/ui'

export default function DownloadsPage() {
  const records = useDownloads((s) => s.records)
  const sorted = useMemo(
    () =>
      Object.values(records).sort(
        (a, b) => a.title.localeCompare(b.title, 'es') || (a.subtitle ?? '').localeCompare(b.subtitle ?? '', 'es', { numeric: true }),
      ),
    [records],
  )
  const [free, setFree] = useState<number | undefined>()
  const used = usedBytes(records)
  useEffect(() => {
    void freeBytes().then(setFree)
  }, [used])

  return (
    <>
      <ScreenHeader title="Descargas" />
      {offlineSupported() ? <StorageMeter used={used} free={free} /> : null}
      {!offlineSupported() ? (
        <Empty icon={<TriangleAlert />} title="No disponible">
          Este navegador no permite guardar vídeos para verlos sin conexión.
        </Empty>
      ) : !sorted.length ? (
        <Empty icon={<ArrowDownCircle />} title="Sin descargas">
          Pulsa el icono de descarga en una película o episodio para verlo sin conexión.
        </Empty>
      ) : (
        <div className="py-2">
          <Section footer="Las descargas avanzan con la app abierta: si la cierras o pasa a segundo plano se pausan y continúan al volver.">
            {sorted.map((r) => (
              <DownloadRow key={r.id} record={r} />
            ))}
          </Section>
        </div>
      )}
    </>
  )
}

/** Espacio ocupado por las descargas y disponible, con una barra de proporción. */
function StorageMeter({ used, free }: { used: number; free?: number }) {
  const total = used + (free ?? 0)
  const fraction = total > 0 ? Math.min(1, used / total) : 0
  return (
    <div className="px-4 pb-2 pt-1">
      <div className="flex items-baseline justify-between text-xs text-zinc-500">
        <span>
          Ocupado <span className="font-medium text-zinc-200">{formatBytes(used)}</span>
        </span>
        {free !== undefined ? (
          <span>
            Disponible <span className="font-medium text-zinc-200">{formatBytes(free)}</span>
          </span>
        ) : null}
      </div>
      <div
        className="mt-1.5 h-1.5 overflow-hidden rounded-full bg-zinc-800"
        role="meter"
        aria-label="Espacio ocupado por las descargas"
        aria-valuemin={0}
        aria-valuemax={100}
        aria-valuenow={Math.round(fraction * 100)}
      >
        {/* Mínimo visible si hay algo descargado */}
        <div className="h-full rounded-full bg-accent" style={{ width: used > 0 ? `max(${fraction * 100}%, 4px)` : 0 }} />
      </div>
    </div>
  )
}

function DownloadRow({ record: r }: { record: DownloadRecord }) {
  const play = usePlay()
  const inLibrary = useLibrary((s) => s.items.some((i) => i.files.some((f) => f.id === r.id)))
  const [confirm, setConfirm] = useState(false)
  return (
    <div className="flex items-center gap-3 px-4 py-2.5">
      <span className="relative h-[66px] w-11 shrink-0 overflow-hidden rounded bg-zinc-800">
        <Img src={r.posterURL} className="absolute inset-0 size-full object-cover" />
      </span>
      <div className="min-w-0 flex-1 space-y-1">
        <p className="truncate text-[15px] font-semibold">{r.title}</p>
        {r.subtitle ? <p className="text-xs">{r.subtitle}</p> : null}
        {r.state === 'completed' ? (
          <p className="flex items-center gap-1 text-xs text-green-400">
            <CircleCheck className="size-3.5" /> {formatBytes(r.totalBytes)}
          </p>
        ) : r.state === 'downloading' || r.state === 'queued' ? (
          <>
            <ProgressBar value={downloadFraction(r)} />
            <p className="text-[11px] text-zinc-400">
              {r.state === 'queued' && !r.bytesWritten
                ? 'En cola'
                : `${formatBytes(r.bytesWritten)} de ${formatBytes(r.totalBytes)}${r.state === 'queued' ? ' · en cola' : ''}`}
            </p>
          </>
        ) : r.state === 'paused' ? (
          <p className="text-xs text-orange-400">En pausa · {Math.floor(downloadFraction(r) * 100)}%</p>
        ) : (
          <p className="line-clamp-2 text-xs text-red-400">{r.errorMessage ?? 'Error'}</p>
        )}
      </div>
      {confirm ? (
        <button onClick={() => void remove(r.id)} className="rounded-lg bg-red-500 px-3 py-2 text-sm font-semibold text-white">
          Borrar
        </button>
      ) : (
        <>
          <button onClick={() => setConfirm(true)} className="p-1 text-zinc-500 active:text-red-400" aria-label="Borrar">
            <Trash2 className="size-5" />
          </button>
          {r.state === 'completed' ? (
            <button
              onClick={() => play(r.id)}
              disabled={!inLibrary}
              className={cn('text-accent disabled:opacity-30')}
              aria-label="Reproducir"
            >
              <CirclePlay className="size-8" />
            </button>
          ) : r.state === 'downloading' || r.state === 'queued' ? (
            <button onClick={() => pause(r.id)} className="text-accent" aria-label="Pausar">
              <CirclePause className="size-8" />
            </button>
          ) : (
            <button onClick={() => resume(r.id)} className="text-accent" aria-label="Reanudar">
              <RotateCw className="size-7" />
            </button>
          )}
        </>
      )}
    </div>
  )
}

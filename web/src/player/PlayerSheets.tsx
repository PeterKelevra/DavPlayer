// Paneles del reproductor: pistas (audio o subtítulos, con sincronización) y opciones.
// Equivalente a App/Sources/Player/PlayerSheets.swift.
import { Check, TextSearch } from 'lucide-react'
import { Row, Section, Sheet, cn } from '../components/ui'

export interface Track {
  id: number
  name: string
  /** Subtítulo descargado (no incluido en el fichero). */
  external?: boolean
  /** Idioma de la pista (código del fichero, p. ej. spa), para recordarlo. */
  lang?: string
}

export function TracksSheet({
  kind,
  tracks,
  current,
  onPick,
  onClose,
  delay = 0,
  onDelay,
  onSearch,
}: {
  kind: 'audio' | 'subtitles'
  tracks: Track[]
  current: number
  onPick: (id: number) => void
  onClose: () => void
  delay?: number
  onDelay?: (seconds: number) => void
  onSearch?: () => void
}) {
  const pick = (id: number) => {
    onPick(id)
    onClose()
  }
  return (
    <Sheet title={kind === 'audio' ? 'Audio' : 'Subtítulos'} onClose={onClose}>
      <div className="py-2">
        {kind === 'subtitles' ? (
          <>
            <Section footer="Se descargan y quedan guardados con este vídeo (también sin conexión).">
              <Row onClick={onSearch}>
                <span className="flex items-center gap-2 py-1.5 font-semibold text-accent">
                  <TextSearch className="size-5" /> Buscar subtítulos en español / inglés
                </span>
              </Row>
            </Section>
            <DelaySection delay={delay} onDelay={onDelay!} />
          </>
        ) : null}
        <Section title={kind === 'audio' ? 'Pistas de audio' : 'Pistas de subtítulos'}>
          {kind === 'subtitles' ? <TrackRow name="Desactivados" active={current < 0} onClick={() => pick(-1)} /> : null}
          {tracks.length === 0 ? (
            <Row>
              <span className="text-zinc-400">{kind === 'audio' ? 'Este vídeo no trae pistas de audio.' : 'Este vídeo no trae subtítulos.'}</span>
            </Row>
          ) : null}
          {tracks.map((t) => (
            <TrackRow key={t.id} name={t.name} hint={t.external ? 'Descargado' : undefined} active={t.id === current} onClick={() => pick(t.id)} />
          ))}
        </Section>
      </div>
    </Sheet>
  )
}

function TrackRow({ name, hint, active, onClick }: { name: string; hint?: string; active: boolean; onClick: () => void }) {
  return (
    <Row onClick={onClick} trailing={active ? <Check className="size-5 text-accent" /> : null}>
      <span className="block py-1">{name}</span>
      {hint ? <span className="block text-xs text-zinc-500">{hint}</span> : null}
    </Row>
  )
}

/** Adelantar / retrasar los subtítulos. */
function DelaySection({ delay, onDelay }: { delay: number; onDelay: (seconds: number) => void }) {
  const amount = Math.abs(delay).toLocaleString('es-ES', { minimumFractionDigits: 1, maximumFractionDigits: 1 })
  const text = delay === 0 ? 'Sincronizados' : delay > 0 ? `Retrasados ${amount} s` : `Adelantados ${amount} s`
  const step = (label: string, s: number) => (
    <button
      onClick={() => onDelay(Math.round((delay + s) * 10) / 10)}
      className="min-h-11 flex-1 rounded-lg bg-white/10 font-semibold tabular-nums text-accent active:bg-white/20"
    >
      {label}
    </button>
  )
  return (
    <Section
      title="Sincronización"
      footer="Si los subtítulos salen antes de que hablen, pulsa «+» (retrasar). Si salen tarde, pulsa «−» (adelantar). Se recuerda para este vídeo."
    >
      <div className="space-y-3 p-4">
        <p className="text-center text-xl font-bold tabular-nums">{text}</p>
        <div className="flex gap-2.5">
          {step('−1 s', -1)}
          {step('−0,1 s', -0.1)}
          {step('+0,1 s', 0.1)}
          {step('+1 s', 1)}
        </div>
        {delay !== 0 ? (
          <button onClick={() => onDelay(0)} className="mx-auto block text-accent">
            Volver a 0
          </button>
        ) : null}
      </div>
    </Section>
  )
}

const RATES = [0.75, 1, 1.25, 1.5, 2]

/** Velocidad y ajuste de imagen. */
export function OptionsSheet({
  rate,
  onRate,
  fill,
  onFill,
  onClose,
}: {
  rate: number
  onRate: (r: number) => void
  fill: boolean
  onFill: () => void
  onClose: () => void
}) {
  return (
    <Sheet title="Opciones" onClose={onClose}>
      <div className="py-2">
        <Section title="Velocidad">
          <div className="flex gap-1 p-2">
            {RATES.map((r) => (
              <button
                key={r}
                onClick={() => onRate(r)}
                className={cn('min-h-9 flex-1 rounded-lg text-sm font-semibold', r === rate ? 'bg-zinc-600' : 'active:bg-white/10')}
              >
                {r.toLocaleString('es-ES')}x
              </button>
            ))}
          </div>
        </Section>
        <Section title="Imagen">
          <Row
            onClick={onFill}
            trailing={
              <span className={cn('relative h-7.5 w-12.5 rounded-full transition-colors', fill ? 'bg-green-500' : 'bg-zinc-600')}>
                <span className={cn('absolute top-0.5 size-6.5 rounded-full bg-white transition-all', fill ? 'left-5.5' : 'left-0.5')} />
              </span>
            }
          >
            Rellenar pantalla (recorta bordes)
          </Row>
        </Section>
      </div>
    </Sheet>
  )
}

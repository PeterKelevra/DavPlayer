// Editar con qué nombre/año/tipo se buscan los metadatos de un elemento y, opcionalmente,
// fijar un resultado concreto. Equivalente a App/Sources/Views/MatchEditorView.swift.
import { useEffect, useRef, useState } from 'react'
import { Check, CircleCheck, Circle, CircleHelp, Search, Sparkles, WandSparkles } from 'lucide-react'
import type { SearchResult } from '../core/cinemeta'
import { isEpisode, parseFile } from '../core/filenameParser'
import { fileName, type LibraryFile, type LibraryItem, type MediaKind } from '../core/models'
import { clearOverride, overrideFor, searchCinemeta, setOverride, useLibrary } from '../store/library'
import { Img, Row, Section, Sheet, Spinner, cn } from '../components/ui'

export default function MatchEditor({
  item,
  initialFiles,
  onClose,
  onSaved,
}: {
  item: LibraryItem
  /** Ficheros seleccionados al abrir (undefined = todos los del elemento). */
  initialFiles?: LibraryFile[]
  onClose: () => void
  /** Id del elemento tras aplicar el cambio (puede cambiar al reidentificar). */
  onSaved: (id: string | undefined) => void
}) {
  useLibrary((s) => s.overrides) // repinta si cambian los mapeos
  const [selectedFiles, setSelectedFiles] = useState<Set<string>>(new Set())
  const [title, setTitle] = useState('')
  const [yearText, setYearText] = useState('')
  const [kind, setKind] = useState<MediaKind>('movie')
  const [results, setResults] = useState<SearchResult[]>([])
  /** undefined = mejor coincidencia automática para el nombre. */
  const [selectedID, setSelectedID] = useState<string | undefined>()
  const [searching, setSearching] = useState(false)
  const [saving, setSaving] = useState(false)
  const searchSeq = useRef(0)

  const year = /^\d{4}$/.test(yearText.trim()) ? Number(yearText.trim()) : undefined
  const scope = item.files.filter((f) => selectedFiles.has(f.id))
  const scopeHasOverride = scope.some((f) => overrideFor(f, item))
  const trimmed = title.trim()

  async function search(t = trimmed, k = kind, y = year, keep = selectedID) {
    if (!t) return
    const seq = ++searchSeq.current
    setSearching(true)
    let found = await searchCinemeta(t, k)
    if (!found.length && y !== undefined) found = await searchCinemeta(`${t} ${y}`, k)
    if (seq !== searchSeq.current) return
    // Conserva el resultado elegido aunque no salga en esta búsqueda.
    if (keep && !found.some((r) => r.id === keep) && item.meta?.imdbID === keep) {
      found = [{ id: keep, name: item.meta.name, releaseInfo: item.meta.year, poster: item.meta.poster }, ...found]
    }
    setResults(found)
    setSearching(false)
  }

  useEffect(() => {
    const initial = initialFiles ?? item.files
    setSelectedFiles(new Set(initial.map((f) => f.id)))
    const first = initial[0]
    const o = first ? overrideFor(first, item) : undefined
    let t: string, y: string, k: MediaKind, id: string | undefined
    if (o) {
      ;[t, y, k, id] = [o.title, o.year !== undefined ? String(o.year) : '', o.kind, o.imdbID]
    } else if (initial.length === 1 && initial.length < item.files.length && first) {
      // Un fichero suelto de una ficha con varios: partir de su propio nombre.
      const p = parseFile(first.file)
      ;[t, y, k, id] = [p.title, p.year !== undefined ? String(p.year) : '', isEpisode(p) ? 'series' : 'movie', undefined]
    } else {
      ;[t, y, k, id] = [item.parsedTitle, item.parsedYear !== undefined ? String(item.parsedYear) : '', item.kind, undefined]
    }
    setTitle(t)
    setYearText(y)
    setKind(k)
    setSelectedID(id)
    void search(t, k, /^\d{4}$/.test(y) ? Number(y) : undefined, id)
    // Solo al abrir
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  function toggle(f: LibraryFile) {
    setSelectedFiles((s) => {
      const next = new Set(s)
      if (next.has(f.id)) next.delete(f.id)
      else next.add(f.id)
      return next
    })
  }

  async function save() {
    setSaving(true)
    const id = await setOverride(item, scope, { title: trimmed, year, kind, imdbID: selectedID })
    onSaved(id)
    onClose()
  }

  async function reset() {
    setSaving(true)
    const id = await clearOverride(item, scope)
    onSaved(id)
    onClose()
  }

  return (
    <Sheet
      title="Identificar"
      onClose={saving ? () => {} : onClose}
      tall
      actions={
        <div className="flex items-center gap-4 text-[17px]">
          <button onClick={onClose} disabled={saving} className="text-accent disabled:opacity-40">
            Cancelar
          </button>
          {saving ? (
            <Spinner />
          ) : (
            <button onClick={() => void save()} disabled={!trimmed || !scope.length} className="font-semibold text-accent disabled:opacity-40">
              Guardar
            </button>
          )}
        </div>
      }
    >
      <div className="py-2">
        <Section title="Identificado como">
          {item.meta ? (
            <ResultRow name={item.meta.name} year={item.meta.year} poster={item.meta.poster} subtitle={item.meta.imdbID} />
          ) : (
            <Row>
              <span className="flex items-center gap-2 text-orange-400">
                <CircleHelp className="size-5" /> Sin identificar
              </span>
            </Row>
          )}
          {scopeHasOverride ? (
            <Row>
              <span className="flex items-center gap-2 text-sm text-orange-400">
                <WandSparkles className="size-4" /> Mapeo manual activo
              </span>
            </Row>
          ) : null}
        </Section>

        <Section title="Buscar metadatos como" footer="Cinemeta usa títulos en inglés: si no aparece, prueba con el título original o en inglés.">
          <form
            onSubmit={(e) => {
              e.preventDefault()
              void search()
            }}
            className="divide-y divide-white/10"
          >
            <input
              value={title}
              onChange={(e) => setTitle(e.target.value)}
              placeholder="Título"
              autoCorrect="off"
              autoCapitalize="off"
              enterKeyHint="search"
              className="h-11 w-full bg-transparent px-4 text-[16px] outline-none placeholder:text-zinc-500"
            />
            <input
              value={yearText}
              onChange={(e) => setYearText(e.target.value)}
              placeholder="Año (opcional)"
              inputMode="numeric"
              className="h-11 w-full bg-transparent px-4 text-[16px] outline-none placeholder:text-zinc-500"
            />
            <div className="flex gap-1 p-2">
              {(['movie', 'series'] as const).map((k) => (
                <button
                  type="button"
                  key={k}
                  onClick={() => setKind(k)}
                  className={cn('min-h-8 flex-1 rounded-lg text-sm font-semibold', kind === k ? 'bg-zinc-600' : 'active:bg-white/10')}
                >
                  {k === 'movie' ? 'Película' : 'Serie'}
                </button>
              ))}
            </div>
            <button type="submit" disabled={!trimmed} className="flex h-11 w-full items-center gap-2 px-4 text-accent disabled:opacity-40">
              <Search className="size-5" /> Buscar
              {searching ? <Spinner className="ml-auto" /> : null}
            </button>
          </form>
        </Section>

        <Section title="Resultado">
          <Row onClick={() => setSelectedID(undefined)} trailing={!selectedID ? <Check className="size-5 text-accent" /> : null}>
            <span className="flex items-center gap-2 text-accent">
              <Sparkles className="size-5" /> Mejor coincidencia automática
            </span>
          </Row>
          {results.map((r) => (
            <div key={r.id} onClick={() => setSelectedID(r.id)} className="cursor-pointer active:bg-white/10">
              <ResultRow
                name={r.name}
                year={r.releaseInfo}
                poster={r.poster}
                subtitle={r.id}
                trailing={selectedID === r.id ? <Check className="size-5 text-accent" /> : null}
              />
            </div>
          ))}
        </Section>

        <Section
          title={
            <span className="flex items-center justify-between">
              <span>
                Aplicar a {scope.length} de {item.files.length} ficheros
              </span>
              {item.files.length > 1 ? (
                <button
                  className="text-accent normal-case"
                  onClick={() => setSelectedFiles(scope.length === item.files.length ? new Set() : new Set(item.files.map((f) => f.id)))}
                >
                  {scope.length === item.files.length ? 'Ninguno' : 'Todos'}
                </button>
              ) : null}
            </span>
          }
          footer={
            item.files.length > 1
              ? 'Si un torrent contiene varias películas, selecciona solo los ficheros de una de ellas: el resto conserva su identificación.'
              : undefined
          }
        >
          {item.files.map((f) => {
            const o = overrideFor(f, item)
            const on = selectedFiles.has(f.id)
            return (
              <Row key={f.id} onClick={() => toggle(f)}>
                <span className="flex items-start gap-2.5">
                  {on ? <CircleCheck className="size-5 shrink-0 text-accent" /> : <Circle className="size-5 shrink-0 text-zinc-500" />}
                  <span className="min-w-0">
                    <span className="line-clamp-2 text-xs break-all">{fileName(f.file)}</span>
                    {o ? (
                      <span className="flex items-center gap-1 text-[11px] text-orange-400">
                        <WandSparkles className="size-3" /> Buscado como «{o.title}»
                      </span>
                    ) : null}
                  </span>
                </span>
              </Row>
            )
          })}
        </Section>

        {scopeHasOverride ? (
          <Section>
            <Row onClick={saving ? undefined : () => void reset()}>
              <span className="text-red-400">Restablecer identificación automática</span>
            </Row>
          </Section>
        ) : null}
      </div>
    </Sheet>
  )
}

function ResultRow({
  name,
  year,
  poster,
  subtitle,
  trailing,
}: {
  name: string
  year?: string
  poster?: string
  subtitle?: string
  trailing?: React.ReactNode
}) {
  return (
    <Row trailing={trailing}>
      <span className="flex items-center gap-3">
        <span className="relative h-[60px] w-10 shrink-0 overflow-hidden rounded bg-zinc-800">
          <Img src={poster} className="absolute inset-0 size-full object-cover" />
        </span>
        <span className="min-w-0">
          <span className="block">{name}</span>
          <span className="block text-xs text-zinc-400">{[year, subtitle].filter(Boolean).join(' · ')}</span>
        </span>
      </span>
    </Row>
  )
}

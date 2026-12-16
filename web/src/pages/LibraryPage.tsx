// Películas o Series: cuadrícula con búsqueda, orden y filtros.
// Equivalente a App/Sources/Views/LibraryGridView.swift.
import { useMemo, useState } from 'react'
import { useParams } from 'react-router'
import { Check, Film, ListFilter, Search, Tv } from 'lucide-react'
import { displayName, displayYear, type MediaKind } from '../core/models'
import { normalizedKey } from '../core/filenameParser'
import { genreName } from '../core/misc'
import { useLibrary } from '../store/library'
import { downloadBadge, useDownloads } from '../offline/downloads'
import { PosterGrid } from '../components/posters'
import { Empty, IconButton, Row, ScreenHeader, Section, Sheet } from '../components/ui'
import { useCollections } from './HomePage'

const SORTS = { added: 'Añadidos', title: 'Título', year: 'Año', rating: 'Valoración' } as const
type Sort = keyof typeof SORTS

// Orden y filtros se mantienen al cambiar de pestaña (como el @State de cada pestaña en iOS)
const memory: Record<MediaKind, { sort: Sort; onlyDownloaded: boolean; genre?: string; query: string }> = {
  movie: { sort: 'added', onlyDownloaded: false, query: '' },
  series: { sort: 'added', onlyDownloaded: false, query: '' },
}

export default function LibraryPage({ kind }: { kind: MediaKind }) {
  const items = useLibrary((s) => s.items)
  const servers = useLibrary((s) => s.servers)
  const isScanning = useLibrary((s) => s.isScanning)
  const records = useDownloads((s) => s.records)
  const [state, setStateRaw] = useState(memory[kind])
  const setState = (patch: Partial<typeof state>) => setStateRaw((s) => (memory[kind] = { ...s, ...patch }))
  const [menu, setMenu] = useState(false)

  const all = useMemo(() => items.filter((i) => i.kind === kind), [items, kind])
  const genres = useMemo(() => [...new Set(all.flatMap((i) => i.meta?.genres ?? []))].sort(), [all])

  const filtered = useMemo(() => {
    let list = all
    if (state.query) {
      const q = normalizedKey(state.query)
      list = list.filter((i) => normalizedKey(displayName(i)).includes(q))
    }
    if (state.onlyDownloaded) list = list.filter((i) => downloadBadge(records, i) !== undefined)
    if (state.genre) list = list.filter((i) => i.meta?.genres.includes(state.genre!))
    const rating = (i: (typeof list)[number]) => Number(i.meta?.imdbRating) || 0
    switch (state.sort) {
      case 'title':
        return [...list].sort((a, b) => displayName(a).localeCompare(displayName(b), 'es', { numeric: true }))
      case 'year':
        return [...list].sort((a, b) => (displayYear(b) ?? '').localeCompare(displayYear(a) ?? ''))
      case 'rating':
        return [...list].sort((a, b) => rating(b) - rating(a))
      default:
        return list
    }
  }, [all, state, records])

  return (
    <>
      <ScreenHeader title={kind === 'movie' ? 'Películas' : 'Series'}>
        <IconButton label="Ordenar y filtrar" onClick={() => setMenu(true)}>
          <ListFilter className="size-5" />
        </IconButton>
      </ScreenHeader>
      <div className="px-4 pt-1">
        <label className="flex h-9 items-center gap-2 rounded-lg bg-zinc-800/80 px-2 text-zinc-400">
          <Search className="size-4 shrink-0" />
          <input
            type="search"
            value={state.query}
            onChange={(e) => setState({ query: e.target.value })}
            placeholder="Buscar"
            className="min-w-0 flex-1 bg-transparent text-[16px] text-zinc-100 outline-none placeholder:text-zinc-500"
          />
        </label>
        {state.onlyDownloaded || state.genre ? (
          <p className="pt-2 text-[13px] text-zinc-400">
            {[state.onlyDownloaded && 'Solo descargados', state.genre && genreName(state.genre)].filter(Boolean).join(' · ')}{' '}
            <button className="text-accent" onClick={() => setState({ onlyDownloaded: false, genre: undefined })}>
              Quitar filtros
            </button>
          </p>
        ) : null}
      </div>
      <PosterGrid items={filtered} />
      {filtered.length === 0 && !isScanning ? (
        <Empty icon={kind === 'movie' ? <Film /> : <Tv />} title={state.onlyDownloaded ? 'No hay nada descargado' : 'Catálogo vacío'}>
          {servers.length ? 'Escanea desde Inicio para actualizar el catálogo.' : 'Añade un servidor en Ajustes.'}
        </Empty>
      ) : null}

      {menu ? (
        <Sheet title="Ordenar y filtrar" onClose={() => setMenu(false)}>
          <div className="py-2">
            <Section title="Ordenar">
              {(Object.keys(SORTS) as Sort[]).map((s) => (
                <Row key={s} onClick={() => setState({ sort: s })} trailing={state.sort === s ? <Check className="size-5 text-accent" /> : null}>
                  {SORTS[s]}
                </Row>
              ))}
            </Section>
            <Section title="Filtrar">
              <Row
                onClick={() => setState({ onlyDownloaded: !state.onlyDownloaded })}
                trailing={state.onlyDownloaded ? <Check className="size-5 text-accent" /> : null}
              >
                Solo descargados
              </Row>
            </Section>
            {genres.length ? (
              <Section title="Género">
                <Row onClick={() => setState({ genre: undefined })} trailing={!state.genre ? <Check className="size-5 text-accent" /> : null}>
                  Todos
                </Row>
                {genres.map((g) => (
                  <Row key={g} onClick={() => setState({ genre: g })} trailing={state.genre === g ? <Check className="size-5 text-accent" /> : null}>
                    {genreName(g)}
                  </Row>
                ))}
              </Section>
            ) : null}
          </div>
        </Sheet>
      ) : null}
    </>
  )
}

/** Cuadrícula completa de una fila de Inicio ("Ver todo"). */
export function CollectionPage() {
  const { index = '0' } = useParams()
  const collection = useCollections()[Number(index)]
  return (
    <>
      <ScreenHeader title={collection?.title ?? ''} back />
      {collection ? <PosterGrid items={collection.items} /> : null}
    </>
  )
}

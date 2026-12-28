// Inicio: continuar viendo, descargados, recientes, sin ver, mejor valoradas y géneros.
// Equivalente a HomeView en App/Sources/Views/RootView.swift.
import { useMemo } from 'react'
import { Link } from 'react-router'
import { HardDriveDownload, RefreshCw, TriangleAlert, WifiOff } from 'lucide-react'
import type { LibraryItem } from '../core/models'
import { genreName } from '../core/misc'
import { continueWatching, scan, useLibrary } from '../store/library'
import { downloadBadge, useDownloads } from '../offline/downloads'
import { ContinueCard, HorizontalRow, PosterCard } from '../components/posters'
import { Empty, IconButton, ScreenHeader, Spinner, cn, useOnline } from '../components/ui'

const ROW_LIMIT = 20

export interface Collection {
  title: string
  items: LibraryItem[]
}

/** Filas de carátulas de Inicio, en orden de aparición. También las usa "Ver todo". */
export function useCollections(): Collection[] {
  const items = useLibrary((s) => s.items)
  const progress = useLibrary((s) => s.progress)
  const records = useDownloads((s) => s.records)
  return useMemo(() => {
    const rows: Collection[] = []
    const add = (title: string, list: LibraryItem[]) => list.length && rows.push({ title, items: list })
    const rating = (i: LibraryItem) => Number(i.meta?.imdbRating) || 0
    add('Disponible sin conexión', items.filter((i) => downloadBadge(records, i) !== undefined))
    add('Películas recientes', items.filter((i) => i.kind === 'movie'))
    add('Series recientes', items.filter((i) => i.kind === 'series'))
    add('Sin ver', items.filter((i) => i.files.every((f) => !progress[f.id])))
    add('Mejor valoradas', items.filter((i) => rating(i) >= 7).sort((a, b) => rating(b) - rating(a)))
    // Géneros con al menos 3 títulos, los más numerosos primero.
    const byGenre = new Map<string, LibraryItem[]>()
    for (const item of items) {
      for (const g of item.meta?.genres ?? []) {
        const name = genreName(g)
        byGenre.set(name, [...(byGenre.get(name) ?? []), item])
      }
    }
    ;[...byGenre.entries()]
      .filter(([, list]) => list.length >= 3)
      .sort((a, b) => b[1].length - a[1].length || a[0].localeCompare(b[0]))
      .slice(0, 10)
      .forEach(([genre, list]) => add(genre, [...list].sort((a, b) => rating(b) - rating(a))))
    return rows
  }, [items, progress, records])
}

export default function HomePage() {
  const servers = useLibrary((s) => s.servers)
  const isScanning = useLibrary((s) => s.isScanning)
  const scanStatus = useLibrary((s) => s.scanStatus)
  const lastError = useLibrary((s) => s.lastError)
  const items = useLibrary((s) => s.items)
  const progress = useLibrary((s) => s.progress)
  const cont = useMemo(() => continueWatching(items, progress), [items, progress])
  const collections = useCollections()
  const online = useOnline()

  return (
    <>
      <ScreenHeader title="Inicio">
        <IconButton label="Escanear" onClick={() => void scan()} disabled={isScanning || !online || !servers.length}>
          <RefreshCw className={cn('size-5', isScanning && 'animate-spin')} />
        </IconButton>
      </ScreenHeader>
      <div className="space-y-6 py-3">
        {!online ? (
          <Notice icon={<WifiOff className="size-4" />}>
            Sin conexión. Puedes ver lo que tienes descargado en «Disponible sin conexión».
          </Notice>
        ) : null}
        {!servers.length ? (
          <Empty icon={<HardDriveDownload />} title="Sin servidores">
            Añade tu WebDAV (Real-Debrid, Zurg, rclone, NAS…) en{' '}
            <Link to="/settings" className="text-accent">
              Ajustes
            </Link>{' '}
            para crear el catálogo.
          </Empty>
        ) : null}
        {isScanning ? (
          <div className="flex items-center gap-2 px-4 text-[13px] text-zinc-400">
            <Spinner className="size-4" /> {scanStatus}
          </div>
        ) : null}
        {lastError ? <Notice icon={<TriangleAlert className="size-4" />}>{lastError}</Notice> : null}

        {cont.length ? (
          <section>
            <RowHeader title="Continuar viendo" />
            <HorizontalRow memoryKey="home:continuar">
              {cont.map(({ item, file }) => (
                <ContinueCard key={file.id} item={item} file={file} />
              ))}
            </HorizontalRow>
          </section>
        ) : null}

        {collections.map((c, index) => (
          <section key={c.title}>
            <RowHeader title={c.title} to={c.items.length > ROW_LIMIT / 2 ? `/collection/${index}` : undefined} />
            <HorizontalRow memoryKey={`home:${c.title}`}>
              {c.items.slice(0, ROW_LIMIT).map((item) => (
                <PosterCard key={item.id} item={item} className="w-[120px]" />
              ))}
            </HorizontalRow>
          </section>
        ))}
      </div>
    </>
  )
}

function RowHeader({ title, to }: { title: string; to?: string }) {
  return (
    <div className="flex items-baseline justify-between px-4 pb-2">
      <h2 className="text-xl font-bold">{title}</h2>
      {to ? (
        <Link to={to} className="text-[15px] text-accent">
          Ver todo
        </Link>
      ) : null}
    </div>
  )
}

function Notice({ icon, children }: { icon: React.ReactNode; children: React.ReactNode }) {
  return (
    <div className="mx-4 flex items-start gap-2 rounded-xl bg-orange-500/10 px-3 py-2.5 text-[13px] whitespace-pre-line text-orange-300">
      <span className="mt-0.5 shrink-0">{icon}</span>
      <span>{children}</span>
    </div>
  )
}

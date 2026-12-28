import { createHashRouter, Navigate, NavLink, Outlet, RouterProvider, useLocation } from 'react-router'
import { ArrowDownCircle, Film, House, Settings, Tv } from 'lucide-react'
import { useRef } from 'react'
import { Toasts, cn } from './components/ui'
import { ScrollMemory } from './components/scrollMemory'
import HomePage from './pages/HomePage'
import LibraryPage, { CollectionPage } from './pages/LibraryPage'
import DetailPage from './pages/DetailPage'
import DownloadsPage from './pages/DownloadsPage'
import SettingsPage from './pages/SettingsPage'
import PlayerPage from './pages/PlayerPage'
import { useDownloads } from './offline/downloads'

const TABS = [
  { to: '/', label: 'Inicio', icon: House },
  { to: '/movies', label: 'Películas', icon: Film },
  { to: '/series', label: 'Series', icon: Tv },
  { to: '/downloads', label: 'Descargas', icon: ArrowDownCircle },
  { to: '/settings', label: 'Ajustes', icon: Settings },
]

/** Estructura común: contenido y barra de pestañas (oculta en el reproductor). */
function Layout() {
  const { pathname } = useLocation()
  const inPlayer = pathname.startsWith('/play/')
  // En una ficha o "Ver todo" se mantiene resaltada la pestaña desde la que se entró
  const lastTab = useRef('/')
  const tab = TABS.find((t) => t.to === pathname)?.to
  if (tab) lastTab.current = tab
  const active = tab ?? lastTab.current
  const downloading = useDownloads((s) => Object.values(s.records).some((r) => r.state === 'downloading' || r.state === 'queued'))

  return (
    <>
      <main className={cn('pl-safe pr-safe min-h-dvh', !inPlayer && 'pb-[calc(env(safe-area-inset-bottom)+64px)]')}>
        <Outlet />
      </main>
      {inPlayer ? null : (
        <nav className="pb-safe to-screen-bottom fixed inset-x-0 bottom-0 z-40 border-t border-white/10 bg-zinc-950/90 backdrop-blur-xl">
          <div className="mx-auto flex h-[52px] max-w-xl">
            {TABS.map(({ to, label, icon: Icon }) => (
              <NavLink
                key={to}
                to={to}
                className={cn('flex flex-1 flex-col items-center justify-center gap-0.5 text-[10px]', active === to ? 'text-accent' : 'text-zinc-500')}
              >
                <span className="relative">
                  <Icon className="size-6" />
                  {to === '/downloads' && downloading ? <span className="absolute -top-0.5 -right-1 size-2 rounded-full bg-accent" /> : null}
                </span>
                {label}
              </NavLink>
            ))}
          </div>
        </nav>
      )}
      <Toasts />
      <ScrollMemory />
    </>
  )
}

const router = createHashRouter([
  {
    element: <Layout />,
    children: [
      { index: true, element: <HomePage /> },
      { path: 'movies', element: <LibraryPage key="movie" kind="movie" /> },
      { path: 'series', element: <LibraryPage key="series" kind="series" /> },
      { path: 'collection/:index', element: <CollectionPage /> },
      { path: 'item/:id', element: <DetailPage /> },
      { path: 'downloads', element: <DownloadsPage /> },
      { path: 'settings', element: <SettingsPage /> },
      { path: 'play/:fileId', element: <PlayerPage /> },
      { path: '*', element: <Navigate to="/" replace /> },
    ],
  },
])

export default function App() {
  return <RouterProvider router={router} />
}

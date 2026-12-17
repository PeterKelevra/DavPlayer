// Ajustes: servidores WebDAV, proxy, catálogo y versión.
// Equivalente a App/Sources/Views/SettingsView.swift (+ FolderPickerView.swift).
import { useEffect, useMemo, useState } from 'react'
import { ChevronLeft, ChevronRight, Circle, CircleCheck, Eye, EyeOff, Folder, FolderPlus, Plus, RefreshCw, Share, TriangleAlert, X } from 'lucide-react'
import { isVideo, type DAVItem, type ServerConfig } from '../core/models'
import { relativeTime } from '../core/misc'
import { WebDAVClient, normalizePath } from '../core/webdav'
import { deleteServer, isPasswordMissing, saveServer, scan, setProxyURL, testConnection, useLibrary } from '../store/library'
import { Button, LabeledValue, Row, ScreenHeader, Section, Sheet, Spinner, cn, useOnline } from '../components/ui'

const isStandalone = () => matchMedia('(display-mode: standalone)').matches || (navigator as { standalone?: boolean }).standalone === true

export default function SettingsPage() {
  const servers = useLibrary((s) => s.servers)
  useLibrary((s) => s.passwords) // repinta el aviso de contraseña
  const items = useLibrary((s) => s.items)
  const lastScan = useLibrary((s) => s.lastScan)
  const isScanning = useLibrary((s) => s.isScanning)
  const scanStatus = useLibrary((s) => s.scanStatus)
  const proxyURL = useLibrary((s) => s.proxyURL)
  const [editing, setEditing] = useState<{ server: ServerConfig; isNew: boolean } | null>(null)
  const [proxyDraft, setProxyDraft] = useState(proxyURL)
  const online = useOnline()
  useEffect(() => setProxyDraft(proxyURL), [proxyURL])
  const movies = items.filter((i) => i.kind === 'movie').length

  return (
    <>
      <ScreenHeader title="Ajustes" />
      <div className="py-2">
        <Section title="Servidores WebDAV">
          {servers.map((server) => (
            <Row key={server.id} onClick={() => setEditing({ server, isNew: false })} trailing={<ChevronRight className="size-5 text-zinc-600" />}>
              <span className="flex flex-wrap items-center gap-x-2">
                {server.name}
                {isPasswordMissing(server.id) ? (
                  <span className="flex items-center gap-1 text-xs text-orange-400">
                    <TriangleAlert className="size-3.5" /> Falta la contraseña
                  </span>
                ) : null}
              </span>
              <span className="block truncate text-xs text-zinc-400">
                {server.baseURL} · {server.rootPaths.join(', ')}
              </span>
            </Row>
          ))}
          <Row
            onClick={() =>
              setEditing({
                server: { id: crypto.randomUUID(), name: 'Real-Debrid', baseURL: 'https://dav.real-debrid.com', username: '', rootPaths: ['/torrents'] },
                isNew: true,
              })
            }
          >
            <span className="flex items-center gap-2 text-accent">
              <Plus className="size-5" /> Añadir servidor
            </span>
          </Row>
        </Section>

        <Section
          title="Proxy CORS"
          footer="El navegador no puede hablar directamente con la mayoría de servidores WebDAV (Real-Debrid incluido): las peticiones pasan por este proxy (el Cloudflare Worker rd-proxy de real-debrid-media-manager, ruta /dav). Déjalo vacío si tu servidor ya permite CORS."
        >
          <form
            onSubmit={(e) => {
              e.preventDefault()
              setProxyURL(proxyDraft)
            }}
            className="flex items-center gap-2 pr-2"
          >
            <input
              value={proxyDraft}
              onChange={(e) => setProxyDraft(e.target.value)}
              onBlur={() => setProxyURL(proxyDraft)}
              placeholder="https://rd-proxy.peterkelevra.workers.dev"
              inputMode="url"
              autoCapitalize="off"
              autoCorrect="off"
              className="h-11 min-w-0 flex-1 bg-transparent px-4 text-[16px] outline-none placeholder:text-zinc-600"
            />
          </form>
        </Section>

        <Section title="Catálogo">
          <LabeledValue label="Películas" value={movies} />
          <LabeledValue label="Series" value={items.length - movies} />
          {lastScan ? <LabeledValue label="Último escaneo" value={relativeTime(lastScan)} /> : null}
          <Row onClick={isScanning || !servers.length || !online ? undefined : () => void scan()}>
            {isScanning ? (
              <span className="flex items-center gap-2 text-zinc-400">
                <Spinner className="size-4" /> {scanStatus}
              </span>
            ) : (
              <span className={cn('flex items-center gap-2 text-accent', (!servers.length || !online) && 'opacity-40')}>
                <RefreshCw className="size-5" /> Escanear ahora
              </span>
            )}
          </Row>
        </Section>

        {!isStandalone() ? (
          <Section title="Instalar">
            <Row>
              <span className="flex items-start gap-2 text-sm text-zinc-300">
                <Share className="mt-0.5 size-4 shrink-0 text-accent" />
                En el iPhone, pulsa Compartir → «Añadir a pantalla de inicio» para usar DavPlayer como una app y poder ver las descargas sin conexión.
              </span>
            </Row>
          </Section>
        ) : null}

        <Section footer="Metadatos: Cinemeta (IMDb). Subtítulos: OpenSubtitles. Reproducción: libmedia.">
          <LabeledValue label="Versión" value={<span className="text-xs">{__BUILD_INFO__}</span>} />
        </Section>
      </div>

      {editing ? <ServerEditor server={editing.server} isNew={editing.isNew} onClose={() => setEditing(null)} /> : null}
    </>
  )
}

function ServerEditor({ server: initial, isNew, onClose }: { server: ServerConfig; isNew: boolean; onClose: () => void }) {
  const proxyURL = useLibrary((s) => s.proxyURL)
  const savedPassword = useLibrary((s) => s.passwords[initial.id] ?? '')
  const [name, setName] = useState(initial.name)
  const [urlText, setUrlText] = useState(initial.baseURL)
  const [username, setUsername] = useState(initial.username)
  const [password, setPassword] = useState('')
  const [showPassword, setShowPassword] = useState(false)
  const [paths, setPaths] = useState(initial.rootPaths.filter((p) => p !== '/' || initial.rootPaths.length > 1))
  const [testResult, setTestResult] = useState<string | null>(null)
  const [testing, setTesting] = useState(false)
  const [browsing, setBrowsing] = useState(false)
  const [confirmDelete, setConfirmDelete] = useState(false)

  const config = useMemo((): ServerConfig | undefined => {
    const url = urlText.trim().replace(/\/+$/, '')
    try {
      const u = new URL(url)
      if (!u.protocol.startsWith('http') || !u.host) return undefined
    } catch {
      return undefined
    }
    return { ...initial, name: name.trim() || 'WebDAV', baseURL: url, username: username.trim(), rootPaths: paths.length ? paths : ['/'] }
  }, [initial, name, urlText, username, paths])
  const pwd = password || savedPassword
  const browseClient = config && config.username && pwd ? new WebDAVClient(config, pwd, proxyURL) : undefined

  async function test() {
    if (!config) return setTestResult('URL no válida')
    setTesting(true)
    try {
      const count = await testConnection(config, pwd)
      setTestResult(`✅ Conexión correcta · ${count} elementos en ${config.rootPaths[0] ?? '/'}`)
    } catch (e) {
      setTestResult(`❌ ${e instanceof Error ? e.message : String(e)}`)
    } finally {
      setTesting(false)
    }
  }

  function save() {
    if (!config) return
    saveServer(config, password || undefined)
    onClose()
    void scan()
  }

  const field = 'h-11 w-full bg-transparent px-4 text-[16px] outline-none placeholder:text-zinc-500'
  return (
    <Sheet
      title={isNew ? 'Nuevo servidor' : initial.name}
      onClose={onClose}
      tall
      actions={
        <div className="flex items-center gap-4 text-[17px]">
          <button onClick={onClose} className="text-accent">
            Cancelar
          </button>
          <button onClick={save} disabled={!config || (isNew && !password)} className="font-semibold text-accent disabled:opacity-40">
            Guardar
          </button>
        </div>
      }
    >
      <div className="py-2">
        <Section footer="Real-Debrid: la contraseña WebDAV se genera en real-debrid.com/account (no es la de tu cuenta).">
          <input className={field} value={name} onChange={(e) => setName(e.target.value)} placeholder="Nombre" />
          <input
            className={field}
            value={urlText}
            onChange={(e) => setUrlText(e.target.value)}
            placeholder="URL (https://dav.real-debrid.com)"
            inputMode="url"
            autoCapitalize="off"
            autoCorrect="off"
          />
          <input
            className={field}
            value={username}
            onChange={(e) => setUsername(e.target.value)}
            placeholder="Usuario"
            autoCapitalize="off"
            autoCorrect="off"
            autoComplete="username"
          />
          {/* Con el ojo se puede ver lo escrito (la contraseña de Real-Debrid es larga) */}
          <div className="flex items-center pr-2">
            <input
              className={field}
              type={showPassword ? 'text' : 'password'}
              value={password}
              onChange={(e) => setPassword(e.target.value)}
              placeholder={isNew ? 'Contraseña WebDAV' : 'Contraseña (vacío = no cambiar)'}
              autoComplete="current-password"
              autoCapitalize="off"
              autoCorrect="off"
              spellCheck={false}
            />
            <button
              type="button"
              onClick={() => setShowPassword((v) => !v)}
              aria-label={showPassword ? 'Ocultar contraseña' : 'Mostrar contraseña'}
              className="shrink-0 p-2 text-zinc-400 active:text-zinc-200"
            >
              {showPassword ? <EyeOff className="size-5" /> : <Eye className="size-5" />}
            </button>
          </div>
        </Section>

        <Section
          title="Carpetas a escanear"
          footer={
            browseClient
              ? 'Si no eliges ninguna, se escanea todo el servidor.'
              : 'Rellena URL, usuario y contraseña para poder explorar las carpetas.'
          }
        >
          {paths.map((p) => (
            <Row
              key={p}
              trailing={
                <button onClick={() => setPaths(paths.filter((x) => x !== p))} className="p-1 text-zinc-500" aria-label={`Quitar ${p}`}>
                  <X className="size-5" />
                </button>
              }
            >
              <span className="flex items-center gap-2">
                <Folder className="size-5 shrink-0 fill-current text-accent" /> <span className="truncate">{p}</span>
              </span>
            </Row>
          ))}
          <Row onClick={browseClient ? () => setBrowsing(true) : undefined}>
            <span className={cn('flex items-center gap-2 text-accent', !browseClient && 'opacity-40')}>
              <FolderPlus className="size-5" /> Elegir carpetas…
            </span>
          </Row>
        </Section>

        <Section>
          <Row onClick={testing ? undefined : () => void test()} trailing={testing ? <Spinner /> : null}>
            <span className="text-accent">Probar conexión</span>
          </Row>
          {testResult ? (
            <Row>
              <span className="text-sm break-words">{testResult}</span>
            </Row>
          ) : null}
        </Section>

        {!isNew ? (
          <Section>
            {confirmDelete ? (
              <div className="flex gap-2 p-2">
                <Button variant="secondary" className="flex-1" onClick={() => setConfirmDelete(false)}>
                  Cancelar
                </Button>
                <Button
                  variant="danger"
                  className="flex-1"
                  onClick={() => {
                    deleteServer(initial)
                    onClose()
                  }}
                >
                  Eliminar
                </Button>
              </div>
            ) : (
              <Row onClick={() => setConfirmDelete(true)}>
                <span className="text-red-400">Eliminar servidor</span>
              </Row>
            )}
          </Section>
        ) : null}
      </div>

      {browsing && browseClient ? <FolderPicker client={browseClient} selection={paths} onChange={setPaths} onClose={() => setBrowsing(false)} /> : null}
    </Sheet>
  )
}

/** Explorador de carpetas del WebDAV para elegir qué escanear (selección múltiple). */
function FolderPicker({
  client,
  selection,
  onChange,
  onClose,
}: {
  client: WebDAVClient
  selection: string[]
  onChange: (paths: string[]) => void
  onClose: () => void
}) {
  const [stack, setStack] = useState<string[]>(['/'])
  const path = stack[stack.length - 1]
  const [folders, setFolders] = useState<DAVItem[]>([])
  const [videoCount, setVideoCount] = useState(0)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [filter, setFilter] = useState('')

  /** Rutas sin "/" final y relativas a la URL base del servidor. */
  const normalized = (raw: string) => {
    let p = normalizePath(raw)
    const basePath = normalizePath(new URL(client.config.baseURL).pathname)
    if (basePath.length > 1 && p.startsWith(basePath)) p = p.slice(basePath.length)
    return p.startsWith('/') ? p : '/' + p
  }

  useEffect(() => {
    let cancelled = false
    setLoading(true)
    setError(null)
    setFilter('')
    client
      .list(path)
      .then((items) => {
        if (cancelled) return
        setFolders(items.filter((i) => i.isDirectory).sort((a, b) => a.path.localeCompare(b.path, 'es', { numeric: true })))
        setVideoCount(items.filter((i) => !i.isDirectory && isVideo(i.path)).length)
      })
      .catch((e: unknown) => !cancelled && setError(e instanceof Error ? e.message : String(e)))
      .finally(() => !cancelled && setLoading(false))
    return () => {
      cancelled = true
    }
  }, [client, path])

  const toggle = (p: string) => onChange(selection.includes(p) ? selection.filter((x) => x !== p) : [...selection, p].sort())
  const nameOf = (p: string) => normalizePath(p).split('/').pop() || p
  const visible = filter ? folders.filter((f) => nameOf(f.path).toLowerCase().includes(filter.toLowerCase())) : folders
  const check = (p: string) =>
    selection.includes(p) ? <CircleCheck className="size-6 shrink-0 text-accent" /> : <Circle className="size-6 shrink-0 text-zinc-500" />

  return (
    <Sheet
      title={path === '/' ? 'Servidor' : nameOf(path)}
      onClose={onClose}
      tall
      actions={
        <button onClick={onClose} className="text-[17px] font-semibold text-accent">
          Hecho
        </button>
      }
    >
      <div className="py-2">
        {stack.length > 1 ? (
          <button onClick={() => setStack(stack.slice(0, -1))} className="flex items-center px-3 pb-1 text-accent">
            <ChevronLeft className="size-5" /> Atrás
          </button>
        ) : null}
        <Section>
          <Row onClick={() => toggle(normalized(path))}>
            <span className="flex items-center gap-3">
              {check(normalized(path))}
              <span>
                <span className="block">{path === '/' ? 'Todo el servidor' : 'Esta carpeta'}</span>
                {videoCount ? <span className="block text-xs text-zinc-400">{videoCount} vídeos aquí</span> : null}
              </span>
            </span>
          </Row>
        </Section>
        {loading ? (
          <p className="flex items-center gap-2 px-8 py-3 text-zinc-400">
            <Spinner /> Cargando…
          </p>
        ) : error ? (
          <p className="flex items-center gap-2 px-8 py-3 text-orange-400">
            <TriangleAlert className="size-5 shrink-0" /> {error}
          </p>
        ) : !folders.length ? (
          <p className="px-8 py-3 text-zinc-400">No hay subcarpetas</p>
        ) : (
          <>
            <div className="px-4 py-1">
              <input
                value={filter}
                onChange={(e) => setFilter(e.target.value)}
                placeholder="Filtrar carpetas"
                className="h-9 w-full rounded-lg bg-zinc-800 px-3 text-[16px] outline-none placeholder:text-zinc-500"
              />
            </div>
            <Section title={`Subcarpetas (${folders.length})`}>
              {visible.map((f) => {
                const p = normalized(f.path)
                return (
                  <div key={f.path} className="flex min-h-11 items-center">
                    <button onClick={() => toggle(p)} className="py-2.5 pr-2 pl-4" aria-label={`Seleccionar ${nameOf(f.path)}`}>
                      {check(p)}
                    </button>
                    <button
                      onClick={() => setStack([...stack, p])}
                      className="flex min-w-0 flex-1 items-center gap-2 py-2.5 pr-4 text-left active:bg-white/10"
                    >
                      <Folder className="size-5 shrink-0 text-accent" />
                      <span className="min-w-0 flex-1 truncate">{nameOf(f.path)}</span>
                      <ChevronRight className="size-5 shrink-0 text-zinc-600" />
                    </button>
                  </div>
                )
              })}
            </Section>
          </>
        )}
        {selection.length ? (
          <p className="px-8 pt-2 text-center text-[13px] text-zinc-400">
            {selection.length} carpeta{selection.length === 1 ? '' : 's'} seleccionada{selection.length === 1 ? '' : 's'}
          </p>
        ) : null}
      </div>
    </Sheet>
  )
}

import { lazy, Suspense, useEffect, useMemo, useState } from 'react'
import { useLocation, useNavigate, useParams } from 'react-router'
import { TriangleAlert } from 'lucide-react'
import { clientFor, isPasswordMissing, useLibrary } from '../store/library'
import { localFile, useDownloads } from '../offline/downloads'
import { Spinner } from '../components/ui'
import type { PlayerSource } from '../player/Player'

// libmedia (WASM) solo se descarga al reproducir
const Player = lazy(() => import('../player/Player'))

/** /play/:fileId — reproduce la copia descargada si la hay; si no, en streaming desde el WebDAV. */
export default function PlayerPage() {
  const { fileId = '' } = useParams()
  const id = decodeURIComponent(fileId)
  const navigate = useNavigate()
  const location = useLocation()
  const items = useLibrary((s) => s.items)
  const found = useMemo(() => {
    for (const item of items) {
      const file = item.files.find((f) => f.id === id)
      if (file) return { item, file }
    }
    return undefined
  }, [items, id])
  const completed = useDownloads((s) => s.records[id]?.state === 'completed')
  const [source, setSource] = useState<PlayerSource | null>(null)
  const [error, setError] = useState<string | null>(null)

  // Al abrir directamente esta URL no hay pantalla anterior: se vuelve a Inicio
  const close = () => (location.key === 'default' ? navigate('/', { replace: true }) : navigate(-1))

  useEffect(() => {
    if (!found) return
    let cancelled = false
    void (async () => {
      const local = completed ? await localFile(id) : undefined
      if (cancelled) return
      if (local) return setSource({ src: local, isLocal: true })
      const serverID = found.file.file.serverID
      const client = clientFor(serverID)
      if (!client) return setError('El servidor de este vídeo ya no está configurado.')
      if (!navigator.onLine) return setError('Sin conexión: este vídeo no está descargado en el dispositivo.')
      if (isPasswordMissing(serverID)) return setError(`Falta la contraseña del servidor «${client.config.name}». Escríbela en Ajustes.`)
      setSource({
        src: client.requestURL(found.file.file.path),
        headers: { Authorization: client.authorizationHeader },
        isLocal: false,
      })
    })()
    return () => {
      cancelled = true
    }
    // Se resuelve una vez por fichero: si cambia el catálogo durante la reproducción no se reinicia
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [id, !!found])

  if (!found || error) {
    return (
      <div className="to-screen-bottom fixed inset-0 z-50 flex flex-col items-center justify-center gap-4 bg-black p-8 text-center">
        <TriangleAlert className="size-10" />
        <p>{error ?? 'Este vídeo ya no está en el catálogo.'}</p>
        <button onClick={close} className="rounded-xl bg-accent px-5 py-2.5 font-semibold text-white">
          Cerrar
        </button>
      </div>
    )
  }
  const loading = (
    <div className="to-screen-bottom fixed inset-0 z-50 flex items-center justify-center bg-black">
      <Spinner className="size-10 text-white" />
    </div>
  )
  if (!source) return loading
  return (
    <Suspense fallback={loading}>
      <Player item={found.item} file={found.file} source={source} onClose={close} />
    </Suspense>
  )
}

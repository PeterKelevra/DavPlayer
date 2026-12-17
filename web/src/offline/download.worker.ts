/// <reference lib="webworker" />
/**
 * Descarga un fichero a OPFS (almacenamiento privado del navegador) con una sola petición de rango.
 * Se escribe con createSyncAccessHandle, que solo funciona dentro de un worker.
 *
 * Reanudación: lo ya escrito en disco es correcto (se escribe en orden), así que al reanudar
 * se pide desde el tamaño actual del fichero hasta el final, sin repetir nada de lo ya descargado.
 * Pausar aborta la petición en curso.
 */

export interface StartMessage {
  type: 'start'
  /** Nombre del fichero en OPFS. */
  name: string
  /** URL del fichero (la del proxy, si lo hay). */
  url: string
  /** Cabeceras de la petición (Authorization). */
  headers: Record<string, string>
  /** Tamaño total en bytes (0 = desconocido: se toma de Content-Range). */
  size: number
  /** true = continuar desde lo que ya hay en disco; false = empezar de cero. */
  resume: boolean
}

export type WorkerIn = StartMessage | { type: 'pause' }

export type WorkerOut =
  | { type: 'progress'; received: number; size: number }
  | { type: 'done'; size: number }
  | { type: 'paused'; received: number }
  | { type: 'error'; message: string; received: number }

/** Reintentos ante cortes de red: cada uno pide solo lo que falta desde el último byte escrito. */
const RETRIES = 3
/** Cada cuántos bytes se asegura en disco lo descargado, por si la app se cierra a mitad. */
const FLUSH_EVERY = 32 * 1024 * 1024

const controller = new AbortController()
let paused = false

function post(m: WorkerOut) {
  self.postMessage(m)
}

async function run({ name, url, headers, size, resume }: StartMessage) {
  const root = await navigator.storage.getDirectory()
  const dir = await root.getDirectoryHandle('offline', { create: true })
  const fh = await dir.getFileHandle(name, { create: true })
  const ah = await fh.createSyncAccessHandle()
  let pos = 0
  let lastPost = 0
  try {
    if (resume && (!size || ah.getSize() <= size)) pos = ah.getSize()
    else ah.truncate(0)
    let total = size
    let failures = 0
    while (total === 0 || pos < total) {
      try {
        // Una sola petición desde donde se quedó hasta el final, como las apps nativas
        const res = await fetch(url, {
          headers: { ...headers, Range: `bytes=${pos}-` },
          signal: controller.signal,
        })
        if (res.status === 401 || res.status === 403) {
          throw new FatalError(`El servidor ha rechazado el usuario o la contraseña (HTTP ${res.status}). Revísalos en Ajustes.`)
        }
        // 416 = ya no queda nada por pedir (lo que hay en disco es el fichero entero)
        if (res.status === 416 && pos > 0) {
          if (!total) total = pos
          break
        }
        // 206 = rango correcto. Un 200 solo vale si se empieza desde 0 (el servidor manda el fichero entero)
        if (res.status !== 206 && !(res.status === 200 && pos === 0)) {
          throw new FatalError(`Error del servidor (HTTP ${res.status})`)
        }
        if (res.status === 206) {
          const m = /bytes\s+(\d+)-\d+\/(\d+|\*)/.exec(res.headers.get('Content-Range') ?? '')
          if (m && Number(m[1]) !== pos) throw new FatalError('El servidor devolvió un rango distinto del pedido')
          if (m && m[2] !== '*' && !total) total = Number(m[2])
        } else if (!total) {
          total = Number(res.headers.get('Content-Length') ?? 0)
        }
        if (!res.body) throw new Error('Respuesta vacía')
        const reader = res.body.getReader()
        let flushed = pos
        for (;;) {
          const { done, value } = await reader.read()
          if (done) break
          if (total && pos + value.byteLength > total) throw new FatalError('El servidor envió más datos de los pedidos')
          // write() puede escribir menos bytes de los pedidos: se repite hasta completar
          let written = 0
          while (written < value.byteLength) {
            const n = ah.write(value.subarray(written), { at: pos + written })
            if (n <= 0) throw new FatalError('No se pudo escribir en el dispositivo (¿falta espacio?)')
            written += n
          }
          pos += value.byteLength
          failures = 0
          if (pos - flushed >= FLUSH_EVERY) {
            ah.flush()
            flushed = pos
          }
          if (Date.now() - lastPost > 250) {
            lastPost = Date.now()
            post({ type: 'progress', received: pos, size: total })
          }
        }
        // Sin tamaño conocido, el final de la respuesta es el final del fichero
        if (!total) {
          total = pos
          break
        }
        if (pos < total) throw new Error('La descarga se cortó antes de terminar')
      } catch (e) {
        if (paused) throw e
        if (e instanceof FatalError || ++failures > RETRIES) throw e
        ah.flush()
        await new Promise((r) => setTimeout(r, 1500 * failures))
      }
    }
    ah.flush()
    // Comprobación final: el fichero en disco debe tener exactamente el tamaño esperado
    if (total && ah.getSize() !== total) throw new FatalError(`Tamaño incorrecto en disco (${ah.getSize()} de ${total})`)
    ah.close()
    post({ type: 'done', size: total })
  } catch (e) {
    try {
      ah.flush()
      ah.close()
    } catch {
      /* ya cerrado */
    }
    if (paused) post({ type: 'paused', received: pos })
    else {
      const message = e instanceof Error ? (e.name === 'QuotaExceededError' ? 'No queda espacio en el dispositivo' : e.message) : String(e)
      post({ type: 'error', message: message === 'Failed to fetch' || message === 'Load failed' ? 'Se ha perdido la conexión' : message, received: pos })
    }
  }
}

class FatalError extends Error {}

self.onmessage = (e: MessageEvent<WorkerIn>) => {
  if (e.data.type === 'start') {
    // Fallos al abrir el fichero (OPFS no disponible, modo privado…) también se notifican
    run(e.data).catch((err: unknown) =>
      post({ type: 'error', message: `No se puede guardar en el dispositivo: ${err instanceof Error ? err.message : String(err)}`, received: 0 }),
    )
  }
  else if (e.data.type === 'pause') {
    paused = true
    controller.abort()
  }
}

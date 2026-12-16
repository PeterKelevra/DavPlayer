// Almacén clave-valor en IndexedDB: el catálogo puede crecer más que el límite de localStorage (~5 MB).
const DB_NAME = 'davplayer'
const STORE = 'kv'

let dbPromise: Promise<IDBDatabase> | undefined

function openDb(): Promise<IDBDatabase> {
  dbPromise ??= new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, 1)
    req.onupgradeneeded = () => req.result.createObjectStore(STORE)
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => reject(req.error)
  })
  return dbPromise
}

async function run<T>(mode: IDBTransactionMode, op: (store: IDBObjectStore) => IDBRequest<T>): Promise<T> {
  const db = await openDb()
  return new Promise<T>((resolve, reject) => {
    const tx = db.transaction(STORE, mode)
    const req = op(tx.objectStore(STORE))
    tx.oncomplete = () => resolve(req.result)
    tx.onerror = () => reject(tx.error)
    tx.onabort = () => reject(tx.error)
  })
}

export const idb = {
  get: <T>(key: string) => run<T | undefined>('readonly', (s) => s.get(key) as IDBRequest<T | undefined>),
  set: (key: string, value: unknown) => run('readwrite', (s) => s.put(value, key)).then(() => undefined),
  del: (key: string) => run('readwrite', (s) => s.delete(key)).then(() => undefined),
}

/**
 * Guarda en IndexedDB una parte del estado cada vez que cambia (agrupando los cambios seguidos).
 * `select` debe devolver la misma referencia mientras no cambie.
 */
export function persistSlice<S, T>(
  store: { subscribe: (fn: (s: S, prev: S) => void) => () => void },
  key: string,
  select: (s: S) => T,
  delay = 400,
) {
  let timer: ReturnType<typeof setTimeout> | undefined
  let latest: T | undefined
  const flush = () => {
    timer = undefined
    void idb.set(key, latest).catch((e: unknown) => console.error(`[idb] no se pudo guardar ${key}`, e))
  }
  store.subscribe((s, prev) => {
    const v = select(s)
    if (v === select(prev)) return
    latest = v
    if (!timer) timer = setTimeout(flush, delay)
  })
  // Al cerrar u ocultar la app se guarda lo pendiente
  addEventListener('pagehide', () => {
    if (timer) {
      clearTimeout(timer)
      flush()
    }
  })
}

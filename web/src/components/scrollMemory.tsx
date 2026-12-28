// Recordar el scroll: al volver atrás (p. ej. de una ficha a un listado) la pantalla queda donde estaba.
// Sustituye a ScrollRestoration de react-router, que en Inicio no recuperaba la posición, y además
// recuerda la posición de las filas horizontales de carátulas.
import { useEffect, useLayoutEffect, useRef } from 'react'
import { useLocation, useNavigationType } from 'react-router'

/** Posición vertical de cada entrada del historial (por location.key). */
const pagePositions = new Map<string, number>()
/** Posición de cada fila horizontal (por su clave). */
const rowPositions = new Map<string, number>()

/** Aplica un scroll cuando el contenido ya es lo bastante alto (puede tardar unos fotogramas en pintarse). */
function scrollWhenReady(apply: () => boolean, cancelled: () => boolean) {
  const start = performance.now()
  const step = () => {
    if (cancelled() || apply() || performance.now() - start > 1000) return
    requestAnimationFrame(step)
  }
  step()
}

/** Va en el layout: guarda la posición de cada pantalla y la recupera al volver atrás. */
export function ScrollMemory() {
  const { key } = useLocation()
  const navType = useNavigationType()
  const current = useRef(key)
  const userScrolled = useRef(false)

  useEffect(() => {
    if ('scrollRestoration' in history) history.scrollRestoration = 'manual'
    // La clave se toma del historial y no del estado de React: al navegar, el navegador puede
    // avisar del scroll de la pantalla nueva antes de que React la haya pintado
    const onScroll = () => pagePositions.set((history.state as { key?: string } | null)?.key ?? 'default', window.scrollY)
    // Si el usuario toca o mueve la rueda mientras se recupera la posición, se le deja hacer
    const onUser = () => (userScrolled.current = true)
    addEventListener('scroll', onScroll, { passive: true })
    addEventListener('touchstart', onUser, { passive: true })
    addEventListener('wheel', onUser, { passive: true })
    return () => {
      removeEventListener('scroll', onScroll)
      removeEventListener('touchstart', onUser)
      removeEventListener('wheel', onUser)
    }
  }, [])

  useLayoutEffect(() => {
    current.current = key
    userScrolled.current = false
    const target = navType === 'POP' ? (pagePositions.get(key) ?? 0) : 0
    let done = false
    scrollWhenReady(
      () => {
        const max = document.documentElement.scrollHeight - window.innerHeight
        window.scrollTo(0, Math.min(target, Math.max(0, max)))
        return max >= target
      },
      () => done || userScrolled.current || current.current !== key,
    )
    return () => {
      done = true
    }
  }, [key, navType])

  return null
}

/** Para una fila con scroll horizontal: recuerda su posición mientras la app está abierta. */
export function useRowScrollMemory<T extends HTMLElement>(memoryKey: string | undefined) {
  const ref = useRef<T>(null)
  useLayoutEffect(() => {
    const el = ref.current
    if (!el || !memoryKey) return
    const target = rowPositions.get(memoryKey) ?? 0
    let done = false
    if (target > 0) {
      scrollWhenReady(
        () => {
          el.scrollLeft = target
          return el.scrollWidth - el.clientWidth >= target
        },
        () => done,
      )
    }
    const onScroll = () => rowPositions.set(memoryKey, el.scrollLeft)
    el.addEventListener('scroll', onScroll, { passive: true })
    return () => {
      done = true
      el.removeEventListener('scroll', onScroll)
    }
  }, [memoryKey])
  return ref
}

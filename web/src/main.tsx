import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { loadLibrary, refreshIfStale } from './store/library'
import { loadDownloads } from './offline/downloads'
import { loadSubtitles } from './store/subtitles'
import { loadLibmedia } from './player/libmedia'
import { watchViewportGap } from './viewportGap'
import App from './App'
import './index.css'

watchViewportGap()

// El estado se lee de IndexedDB antes de pintar (si no, el catálogo parecería vacío un instante)
async function start() {
  await loadLibrary()
  await Promise.all([loadDownloads().catch((e: unknown) => console.error('[descargas]', e)), loadSubtitles()])
  createRoot(document.getElementById('root')!).render(
    <StrictMode>
      <App />
    </StrictMode>,
  )
  void refreshIfStale()
  // libmedia y el reproductor se cargan en segundo plano: así cualquier botón de reproducir
  // (Inicio, Descargas, ficha) activa el audio en el mismo toque y el vídeo arranca solo
  const warm = () => {
    void loadLibmedia().catch(() => {})
    void import('./player/Player').catch(() => {})
  }
  if ('requestIdleCallback' in window) requestIdleCallback(warm, { timeout: 4000 })
  else setTimeout(warm, 2000)
}
void start()

// Service worker (solo en la build): la app abre sin conexión y guarda carátulas y decodificadores
if (import.meta.env.PROD && 'serviceWorker' in navigator) {
  addEventListener('load', () => {
    navigator.serviceWorker.register('./sw.js').catch((e: unknown) => console.warn('[sw]', e))
  })
}

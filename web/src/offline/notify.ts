// Avisos al terminar o fallar una descarga. Con la app a la vista, un aviso dentro de la app;
// en segundo plano (u otra pestaña), una notificación del sistema a través del service worker.
// En el iPhone las notificaciones web solo existen con la app instalada en la pantalla de inicio.
import { toast } from '../components/ui'

const supported = () => typeof Notification !== 'undefined'

/** Pide permiso para notificar. Debe llamarse dentro de un toque (Safari lo exige). */
export function requestNotificationPermission() {
  if (supported() && Notification.permission === 'default') void Notification.requestPermission().catch(() => {})
}

export async function notifyDownload(name: string, error?: string) {
  const title = error ? 'La descarga ha fallado' : 'Descarga terminada'
  const body = error ? `${name}: ${error}` : `${name} ya se puede ver sin conexión`
  if (document.visibilityState === 'visible' || !supported() || Notification.permission !== 'granted') {
    toast(`${title}: ${error ? body : name}`, error ? 'error' : 'info')
    return
  }
  const options: NotificationOptions = { body, icon: './icon-192.png', badge: './icon-192.png', data: { url: './#/downloads' } }
  try {
    const reg = await navigator.serviceWorker?.getRegistration()
    if (reg) return await reg.showNotification(title, options)
    new Notification(title, options) // sin service worker (modo desarrollo)
  } catch {
    toast(`${title}: ${error ? body : name}`, error ? 'error' : 'info')
  }
}

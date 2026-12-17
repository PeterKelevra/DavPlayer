// Fallo de iOS con las PWA instaladas (barra de estado transparente): a veces, al abrir la app o
// al volver de segundo plano, la ventana mide la pantalla MENOS la barra de estado aunque la página
// se pinta desde arriba del todo. Lo fijado abajo (barra de pestañas, paneles, reproductor) queda
// entonces ~60 pt por encima del borde. Se mide esa diferencia y se guarda en --viewport-gap para
// bajar esos elementos hasta el borde real de la pantalla (clase .to-screen-bottom en index.css).

const isIOS = () => /iP(hone|ad|od)/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)

const isStandalone = () =>
  matchMedia('(display-mode: standalone)').matches || (navigator as { standalone?: boolean }).standalone === true

function update() {
  let gap = 0
  // Solo iOS: en Android la pantalla incluye barras del sistema y la diferencia es legítima
  if (isIOS() && isStandalone()) {
    // screen.width/height no se intercambian al girar en iOS: se toma según la orientación
    const landscape = matchMedia('(orientation: landscape)').matches
    const screenHeight = landscape ? Math.min(screen.width, screen.height) : Math.max(screen.width, screen.height)
    const diff = screenHeight - window.innerHeight
    // Solo se corrige el fallo (unos 20-60 px); cualquier otra diferencia se deja como está
    if (diff > 0 && diff <= 80) gap = diff
  }
  document.documentElement.style.setProperty('--viewport-gap', `${gap}px`)
}

export function watchViewportGap() {
  update()
  for (const ev of ['resize', 'orientationchange', 'pageshow', 'focus']) addEventListener(ev, () => requestAnimationFrame(update))
  document.addEventListener('visibilitychange', () => document.visibilityState === 'visible' && setTimeout(update, 50))
  // iOS a veces corrige (o estropea) la altura un instante después de abrir
  setTimeout(update, 500)
}

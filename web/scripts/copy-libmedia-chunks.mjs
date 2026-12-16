// libmedia carga en diferido sus fragmentos (p. ej. el renderizador de subtítulos) desde la misma
// carpeta que su módulo. En la build esa carpeta es /assets/, así que se copian ahí desde el paquete.
import { cpSync, mkdirSync, readdirSync } from 'node:fs'
import { join } from 'node:path'

const src = join('node_modules', '@libmedia', 'avplayer', 'dist', 'esm')
const dst = join('public', 'assets')
mkdirSync(dst, { recursive: true })
let n = 0
for (const f of readdirSync(src)) {
  if (/\.avplayer\.js$/.test(f)) {
    cpSync(join(src, f), join(dst, f))
    n++
  }
}
console.log(`libmedia: ${n} fragmentos copiados a public/assets/`)

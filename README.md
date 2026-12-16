# DavPlayer

Reproductor para iOS/iPadOS, Android y web (PWA) al estilo de Infuse o VidHub. Crea un catálogo de películas y series a partir de un WebDAV (Real-Debrid, Zurg, rclone, NAS…) y usa los metadatos de Cinemeta (IMDb).

- **Catálogo**: escanea el WebDAV de forma recursiva, interpreta los nombres de release (`S01E02`, `1x02`, `Cap.205`, año, calidad…) y busca carátula, fondo, sinopsis y episodios en Cinemeta.
- **Reproductor propio con VLCKit**: MKV, HEVC, AV1, DTS, TrueHD, subtítulos ASS/PGS y selección de pistas de audio y subtítulos. Guarda por dónde vas en cada fichero para poder continuar.
- **Reproductor externo**: «Abrir en VLC» (URL scheme `vlc-x-callback`).
- **Descargas offline** en segundo plano, con pausa y reanudación, y una notificación al terminar o fallar (también en Android y en la web). Las carátulas llevan un icono: verde si está descargado entero, naranja si es una descarga parcial de una serie. Los ficheros también se ven desde la app Archivos.
- Las contraseñas se guardan en el Llavero.

## Instalar en el iPhone (SideStore)

1. Instala [SideStore](https://github.com/SideStore/SideStore) con [iloader](https://github.com/nab138/iloader) (una vez, con un ordenador).
2. En SideStore → **Sources → +**, añade:
   ```
   https://raw.githubusercontent.com/PeterKelevra/DavPlayer/main/source.json
   ```
3. Instala **DavPlayer** desde la Source. Las versiones nuevas aparecen como actualización y SideStore renueva la firma cada 7 días.

## Instalar en Android

1. Descarga `DavPlayer-<versión>.apk` de la [última release](https://github.com/PeterKelevra/DavPlayer/releases/latest) y ábrelo (Android pedirá permitir instalar apps de esa fuente).
2. Para recibir las actualizaciones solo: instala [Obtainium](https://github.com/ImranR98/Obtainium) y añade `https://github.com/PeterKelevra/DavPlayer`.

En Android no hay caducidad ni firma semanal: la app queda instalada como cualquier otra.

## Versión web (PWA)

La carpeta `web/` es la misma app para el navegador, pensada para instalarla en el iPhone desde Safari (Compartir → «Añadir a pantalla de inicio»): Inicio, Películas, Series, ficha, Descargas y Ajustes, con las mismas funciones que la app iOS.

- **Reproductor propio con [libmedia](https://github.com/zhaohappy/libmedia)** (FFmpeg compilado a WebAssembly): MKV, HEVC, AC3/DTS y subtítulos incrustados sin pasar por el reproductor del sistema. Pistas de audio y subtítulos, búsqueda en OpenSubtitles, sincronización de subtítulos, velocidad, rellenar pantalla y continuar donde se dejó.
- **Descargas para ver sin conexión** en el almacenamiento privado del navegador (OPFS), con pausa y reanudación. La app abre sin red gracias al service worker, que también guarda las carátulas y los decodificadores de libmedia.
- Diferencias con la app nativa: las descargas solo avanzan con la app abierta en primer plano (iOS suspende las PWA; al volver continúan donde se quedaron), y la contraseña WebDAV se guarda en el almacenamiento de la web, no en el Llavero.

### Proxy CORS (necesario)

El navegador no puede hacer peticiones WebDAV a otro dominio si el servidor no lo permite (CORS), y Real-Debrid no lo permite. Se usa el mismo Cloudflare Worker que real-debrid-media-manager (`rd-proxy`, en `worker/` de ese repositorio), que tiene una ruta `/dav` para esto: solo reenvía a `dav.real-debrid.com` y solo desde las webs permitidas (localhost siempre). No guarda nada.

Por defecto la web usa `https://rd-proxy.peterkelevra.workers.dev`; se puede cambiar en Ajustes → Proxy CORS o en la build con la variable `DAV_PROXY_URL` del repositorio. Para otros servidores WebDAV (NAS, rclone…) hay que añadir su host a `DAV_HOSTS` en el worker.

### Compilar y publicar

```sh
cd web
npm install          # aplica también el parche de libmedia (patches/)
npm run dev          # servidor de desarrollo (hace él mismo de proxy WebDAV: no necesita el worker)
npm test             # tests de la lógica central (los mismos casos que DavCore)
npm run build        # dist/
```

Cada push a `main` que toque `web/` se publica en GitHub Pages (`.github/workflows/web.yml`; en Settings → Pages hay que elegir «GitHub Actions» como origen).

## Publicar una versión nueva

```sh
scripts/release.sh 0.3.0 "Novedades de la versión"
```
Compila el `.ipa` y la `.apk`, crea la release en GitHub con ambos y actualiza `source.json`.
Para solo generar uno de ellos (siempre en `build/`, con nombre fijo): `scripts/build-ipa.sh` → `build/DavPlayer.ipa` (iloader), `scripts/build-apk.sh` → `build/DavPlayer.apk`.

La `.apk` se firma con `android/davplayer-release.jks` y `android/keystore.properties`, que **no están en el repositorio**: guarda una copia. Si se pierde la clave, las versiones nuevas no se podrán instalar encima de las anteriores (habría que desinstalar).

## Estructura

```
Packages/DavCore/      Lógica pura en Swift, con tests: WebDAV, parser de nombres, Cinemeta, agrupación
App/Sources/
  Services/            LibraryStore (catálogo y progreso), DownloadManager, Keychain, Persistence
  Player/              PlayerModel (VLCKit) y PlayerView (controles)
  Views/               Inicio, Películas, Series, ficha, Descargas, Ajustes
project.yml            Definición del proyecto para XcodeGen
web/
  src/core/            Lógica en TypeScript (port de DavCore, mismos tests): WebDAV, parser, Cinemeta, agrupación
  src/player/          Reproductor con libmedia
  src/offline/         Descargas a OPFS desde un worker
android/
  core/                Lógica en Kotlin (port de DavCore, mismos tests): WebDAV, parser, Cinemeta, agrupación
  app/                 App Android: Jetpack Compose + libVLC, descargas con el gestor del sistema
```

## Compilar

1. Instala **Xcode** desde la App Store y ejecuta `sudo xcode-select -s /Applications/Xcode.app`.
2. Ejecuta `brew install xcodegen` y después `xcodegen generate` en esta carpeta.
3. Abre `DavPlayer.xcodeproj`. En *Signing & Capabilities*, elige tu equipo y cambia el bundle id.
4. Conecta el iPhone y pulsa ▶︎.

Con una cuenta de Apple gratuita la app caduca a los 7 días y hay que volver a instalarla. Con el Apple Developer Program (99 €/año) dura un año, y se puede distribuir por TestFlight o AltStore/SideStore.

## Compilar Android

Necesita el SDK de Android (el de Android Studio vale) y Java 17 o superior:
```sh
cd android && ./gradlew :app:assembleDebug     # o scripts/build-apk.sh para la versión firmada
```

## Tests de la lógica central

`cd android && ./gradlew :core:test` (Kotlin). Para Swift:

```sh
cd Packages/DavCore
swift test                       # con Xcode instalado
# Solo con Command Line Tools:
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
swift test -Xswiftc -F$F -Xlinker -F$F -Xlinker -rpath -Xlinker $F -Xlinker -rpath -Xlinker $L
```

## Real-Debrid

- URL: `https://dav.real-debrid.com`. Carpetas a escanear: `/torrents` (o `/links`).
- La contraseña WebDAV **no es la de tu cuenta**. Se genera en real-debrid.com/account.

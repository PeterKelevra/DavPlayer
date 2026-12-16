/// <reference types="vite/client" />

/** Versión de la build (commit y fecha), definida en vite.config.ts. */
declare const __BUILD_INFO__: string

interface ImportMetaEnv {
  /** URL del proxy CORS por defecto (si no, rd-proxy.peterkelevra.workers.dev). */
  readonly VITE_DAV_PROXY_URL?: string
}

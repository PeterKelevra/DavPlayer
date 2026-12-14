package com.davplayer.app

import android.app.Application
import coil3.ImageLoader
import coil3.PlatformContext
import coil3.SingletonImageLoader
import coil3.disk.DiskCache
import coil3.disk.directory
import coil3.memory.MemoryCache
import coil3.network.okhttp.OkHttpNetworkFetcherFactory
import com.davplayer.app.data.Downloads
import com.davplayer.app.data.Library
import com.davplayer.app.data.Storage
import com.davplayer.app.data.Subtitles
import com.davplayer.core.Http

/** true en builds de prueba (debug o release con -PdavDebuggable); nunca en la APK publicada. */
val android.content.Context.isDebuggable: Boolean
    get() = applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0

class DavApp : Application(), SingletonImageLoader.Factory {
    override fun onCreate() {
        super.onCreate()
        Storage.init(this)
        if (isDebuggable) importDebugPasswords()
        Library.load()
        Subtitles.load()
        Downloads.init(this)
    }

    /**
     * Solo en debug: importa contraseñas dejadas como files/DavPlayer/debug-password-<id>.txt
     * (para probar en el emulador sin teclearlas) y borra el fichero al momento.
     */
    private fun importDebugPasswords() {
        Storage.dir.listFiles { f -> f.name.startsWith("debug-password-") }?.forEach { f ->
            com.davplayer.app.data.Credentials.set(f.readText().trim(), f.name.removePrefix("debug-password-").removeSuffix(".txt"))
            f.delete()
        }
    }

    /** Carátulas con caché en memoria y en disco (no se vuelven a descargar al reabrir). */
    override fun newImageLoader(context: PlatformContext): ImageLoader =
        ImageLoader.Builder(context)
            .components { add(OkHttpNetworkFetcherFactory(callFactory = { Http.client })) }
            .memoryCache { MemoryCache.Builder().maxSizePercent(context, 0.25).build() }
            .diskCache {
                DiskCache.Builder().directory(context.cacheDir.resolve("imagenes")).maxSizeBytes(300L * 1024 * 1024).build()
            }
            .build()
}

package com.davplayer.app.data

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.davplayer.core.Http
import com.davplayer.core.LibraryFile
import com.davplayer.core.LibraryItem
import com.davplayer.core.MediaFile
import com.davplayer.core.MediaKind
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.Request
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.TimeUnit

/**
 * Descargas para ver sin conexión con un descargador propio (OkHttp + peticiones Range):
 * se pueden pausar y reanudar desde donde iban, y si se corta la conexión se reintentan solas.
 * Mientras hay descargas activas, DownloadService (servicio en primer plano) mantiene viva la app
 * y muestra el progreso en una notificación. Al terminar o fallar avisa DownloadNotifier.
 * Los ficheros van a la carpeta privada de la app (Android/data/com.davplayer.app/files/Descargas);
 * mientras se descargan se llaman «<nombre>.part».
 */
object Downloads {
    @Serializable
    enum class State { QUEUED, DOWNLOADING, PAUSED, COMPLETED, FAILED }

    @Serializable
    data class Record(
        val file: MediaFile,
        val itemID: String,
        val title: String,
        val subtitle: String? = null,
        val posterURL: String? = null,
        val relativePath: String,
        val state: State,
        val bytesWritten: Long = 0,
        val totalBytes: Long = 0,
        val errorMessage: String? = null,
        /** Id del gestor de descargas del sistema (versiones anteriores a la 0.3.4). */
        val systemID: Long? = null,
    ) {
        val id: String get() = file.id
        val fraction: Double get() = if (totalBytes > 0) bytesWritten.toDouble() / totalBytes else 0.0
        val isActive: Boolean get() = state == State.DOWNLOADING || state == State.QUEUED
    }

    /** Descargas a la vez; el resto esperan en cola. */
    private const val MAX_PARALLEL = 2
    private const val MAX_RETRIES = 8

    var records by mutableStateOf<Map<String, Record>>(emptyMap())
        private set

    private lateinit var context: Context
    private val io = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val jobs = mutableMapOf<String, Job>()
    private val http by lazy {
        Http.client.newBuilder().readTimeout(30, TimeUnit.SECONDS).retryOnConnectionFailure(true).build()
    }

    val directory: File
        get() = File(context.getExternalFilesDir(null) ?: context.filesDir, "Descargas").apply { mkdirs() }

    fun init(context: Context) {
        this.context = context.applicationContext
        records = (Storage.load<Map<String, Record>>("downloads.json") ?: emptyMap())
            // Ficheros completados que ya no existen → fuera.
            .filterValues { it.state != State.COMPLETED || File(directory, it.relativePath).exists() }
            .mapValues { (_, r) -> migrateLegacy(r) }
        save()
        // Las que estaban en marcha cuando se cerró la app siguen donde iban.
        schedule()
    }

    // region Consultas

    val sortedRecords: List<Record>
        get() = records.values.sortedWith(compareBy({ it.title }, { it.subtitle ?: "" }))

    fun record(file: MediaFile): Record? = records[file.id]

    fun isDownloaded(file: MediaFile): Boolean = records[file.id]?.state == State.COMPLETED

    /** Icono de la carátula: null = nada descargado, true = todo, false = parcialmente. */
    fun badge(item: LibraryItem): Boolean? {
        val done = item.files.count { isDownloaded(it.file) }
        if (done == 0) return null
        return item.kind == MediaKind.MOVIE || done == item.files.size
    }

    fun localFile(file: MediaFile): File? {
        val r = records[file.id]?.takeIf { it.state == State.COMPLETED } ?: return null
        return File(directory, r.relativePath).takeIf { it.exists() }
    }

    val usedBytes: Long
        get() = records.values.filter { it.state == State.COMPLETED }.sumOf { maxOf(it.totalBytes, it.file.size ?: 0) }

    val freeBytes: Long get() = directory.usableSpace

    /** Descargas en marcha o en cola (para la notificación del servicio). */
    val active: List<Record> get() = records.values.filter { it.isActive }

    // endregion

    // region Acciones

    fun download(lf: LibraryFile, item: LibraryItem) {
        val file = lf.file
        val existing = records[file.id]
        if (existing != null && existing.state != State.FAILED) {
            if (existing.state == State.PAUSED) resume(existing)
            return
        }
        val folder = sanitize(item.displayName + (item.displayYear?.let { " ($it)" } ?: ""))
        val subtitle = lf.episode?.let { "T%02d · E%02d".format(lf.season ?: 1, it) }
        put(Record(
            file = file, itemID = item.id, title = item.displayName, subtitle = subtitle,
            posterURL = item.meta?.poster, relativePath = "$folder/${sanitize(file.fileName)}",
            state = State.QUEUED, totalBytes = file.size ?: 0,
        ))
        schedule()
    }

    fun pause(record: Record) {
        val r = records[record.id] ?: return
        if (!r.isActive) return
        jobs.remove(r.id)?.cancel()
        put(r.copy(state = State.PAUSED, errorMessage = null))
        schedule()
    }

    /** Reanuda una pausada o reintenta una fallida, desde lo que ya haya en disco. */
    fun resume(record: Record) {
        val r = records[record.id] ?: return
        if (r.isActive || r.state == State.COMPLETED) return
        put(r.copy(state = State.QUEUED, errorMessage = null))
        schedule()
    }

    fun retry(record: Record) = resume(record)

    fun delete(record: Record) {
        jobs.remove(record.id)?.cancel()
        val f = File(directory, record.relativePath)
        f.delete()
        partFile(record).delete()
        f.parentFile?.takeIf { it.list()?.isEmpty() == true }?.delete()
        records = records - record.id
        save()
        schedule()
    }

    /** El sistema corta el servicio (límite de tiempo de Android 15): se pausa todo. */
    fun pauseAll(message: String? = null) {
        for (r in active) {
            jobs.remove(r.id)?.cancel()
            put(r.copy(state = State.PAUSED, errorMessage = message))
        }
        DownloadService.update(context)
    }

    // endregion

    /** Arranca las que estén en cola hasta llenar los huecos, y el servicio si hay algo activo. */
    private fun schedule() {
        jobs.entries.removeAll { !it.value.isActive }
        val queued = records.values
            .filter { it.isActive && it.id !in jobs }
            .sortedBy { if (it.state == State.DOWNLOADING) 0 else 1 }
        for (r in queued.take(MAX_PARALLEL - jobs.size)) {
            jobs[r.id] = io.launch { run(r.id) }
        }
        DownloadService.update(context)
    }

    private suspend fun run(id: String) {
        var attempt = 0
        try {
            while (true) {
                try {
                    transfer(id)
                    return
                } catch (e: CancellationException) {
                    throw e
                } catch (e: HttpFailure) {
                    fail(id, e.message)
                    return
                } catch (e: IOException) {
                    // Corte de red o servidor caído: se reintenta desde lo descargado.
                    attempt++
                    if (attempt > MAX_RETRIES) {
                        fail(id, "Se ha cortado la conexión. Pulsa reanudar para seguir desde donde iba.")
                        return
                    }
                    update(id) { it.copy(errorMessage = "Reintentando… (${e.message ?: "sin conexión"})") }
                    delay(minOf(30_000L, 2_000L shl (attempt - 1)))
                }
            }
        } finally {
            val me = kotlin.coroutines.coroutineContext[Job]
            withContext(NonCancellable + Dispatchers.Main) {
                if (jobs[id] === me) jobs.remove(id)
                schedule()
            }
        }
    }

    private class HttpFailure(message: String) : Exception(message)

    private suspend fun transfer(id: String) {
        val r = records[id] ?: return
        val client = Library.client(r.file.serverID) ?: throw HttpFailure("Servidor no encontrado")
        if (Library.isPasswordMissing(r.file.serverID)) {
            throw HttpFailure("Falta la contraseña del servidor «${client.config.name}». Vuelve a escribirla en Ajustes.")
        }
        val dest = File(directory, r.relativePath)
        val part = partFile(r)
        part.parentFile?.mkdirs()
        var offset = part.length()
        val request = Request.Builder()
            .url(client.url(r.file.path))
            .header("Authorization", client.authorizationHeader)
            .header("Accept-Encoding", "identity")
            .apply { if (offset > 0) header("Range", "bytes=$offset-") }
            .build()
        update(id) { it.copy(state = State.DOWNLOADING, bytesWritten = offset) }
        val call = http.newCall(request)
        val job = kotlin.coroutines.coroutineContext[Job]
        val cancelHandle = job?.invokeOnCompletion { call.cancel() }
        try {
            call.execute().use { response ->
                val code = response.code
                if (code == 416 && offset > 0 && r.totalBytes > 0 && offset >= r.totalBytes) {
                    finish(id, part, dest, offset); return
                }
                if (code == 401 || code == 403) {
                    throw HttpFailure("El servidor ha rechazado el usuario o la contraseña (HTTP $code). Revísalos en Ajustes.")
                }
                if (code !in 200..299) {
                    if (code >= 500) throw IOException("HTTP $code")
                    throw HttpFailure("Error del servidor (HTTP $code)")
                }
                // 200 en lugar de 206: el servidor no admite reanudar → se empieza de cero.
                val append = code == 206 && offset > 0
                if (!append) offset = 0
                val body = response.body ?: throw IOException("Respuesta vacía")
                val length = body.contentLength()
                val total = if (length > 0) offset + length else r.totalBytes
                update(id) { it.copy(totalBytes = total, bytesWritten = offset, errorMessage = null) }
                var lastUpdate = 0L
                FileOutputStream(part, append).use { out ->
                    body.byteStream().use { input ->
                        val buffer = ByteArray(256 * 1024)
                        while (true) {
                            kotlin.coroutines.coroutineContext.ensureActive()
                            val n = input.read(buffer)
                            if (n < 0) break
                            out.write(buffer, 0, n)
                            offset += n
                            val now = System.currentTimeMillis()
                            if (now - lastUpdate > 700) {
                                lastUpdate = now
                                val written = offset
                                update(id) { it.copy(bytesWritten = written, errorMessage = null) }
                            }
                        }
                    }
                }
                if (total > 0 && offset < total) throw IOException("Descarga incompleta")
                finish(id, part, dest, offset)
            }
        } catch (e: IOException) {
            // Al pausar se cancela la llamada y OkHttp lanza IOException: es una cancelación, no un error.
            kotlin.coroutines.coroutineContext.ensureActive()
            throw e
        } finally {
            cancelHandle?.dispose()
        }
    }

    private suspend fun finish(id: String, part: File, dest: File, size: Long) {
        dest.delete()
        if (!part.renameTo(dest)) throw HttpFailure("No se pudo guardar el fichero")
        // Aunque se haya pausado en el último instante: el fichero ya está entero.
        withContext(NonCancellable + Dispatchers.Main) {
            val r = records[id] ?: return@withContext
            val done = r.copy(state = State.COMPLETED, bytesWritten = size, totalBytes = maxOf(size, r.totalBytes), errorMessage = null)
            put(done)
            DownloadNotifier.notify(context, done)
        }
    }

    private suspend fun fail(id: String, message: String?) {
        var failed: Record? = null
        update(id) { it.copy(state = State.FAILED, errorMessage = message).also { f -> failed = f } }
        failed?.let { withContext(Dispatchers.Main) { DownloadNotifier.notify(context, it) } }
    }

    /** Cambia un registro desde el hilo de descarga, salvo que se haya pausado o borrado mientras tanto. */
    private suspend fun update(id: String, change: (Record) -> Record) {
        withContext(Dispatchers.Main) {
            val r = records[id] ?: return@withContext
            if (!r.isActive) return@withContext
            val next = change(r)
            put(next, force = next.state != r.state)
            DownloadService.update(context)
        }
    }

    private fun partFile(r: Record) = File(directory, r.relativePath + ".part")

    /**
     * Registros del gestor de descargas del sistema (versiones anteriores): se quitan de él y
     * las que no hubieran terminado quedan en pausa para reanudarlas con el descargador propio.
     */
    private fun migrateLegacy(r: Record): Record {
        val id = r.systemID ?: return r
        if (r.state == State.COMPLETED) return r.copy(systemID = null)
        val f = File(directory, r.relativePath)
        if (f.exists() && r.totalBytes > 0 && f.length() >= r.totalBytes) {
            return r.copy(state = State.COMPLETED, bytesWritten = f.length(), systemID = null, errorMessage = null)
        }
        // Quitarla del gestor del sistema borra también lo que llevara: se vuelve a empezar.
        runCatching { context.getSystemService(android.app.DownloadManager::class.java).remove(id) }
        f.delete()
        return r.copy(state = State.PAUSED, bytesWritten = 0, systemID = null, errorMessage = null)
    }

    private fun put(record: Record, force: Boolean = true) {
        records = records + (record.id to record)
        save(force)
    }

    private var lastSave = 0L

    private fun save(force: Boolean = true) {
        val now = System.currentTimeMillis()
        if (!force && now - lastSave < 3000) return
        lastSave = now
        val snapshot = records
        Library.scope.launch(Storage.io) { Storage.save(snapshot, "downloads.json") }
    }

    fun sanitize(name: String): String = name.replace(Regex("""[/\\:?%*|"<>]"""), "_")
}

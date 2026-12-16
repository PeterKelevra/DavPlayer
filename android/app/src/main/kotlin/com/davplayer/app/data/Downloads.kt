package com.davplayer.app.data

import android.app.DownloadManager
import android.content.Context
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.davplayer.core.LibraryFile
import com.davplayer.core.LibraryItem
import com.davplayer.core.MediaFile
import com.davplayer.core.MediaKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import java.io.File

/**
 * Descargas para ver sin conexión con el gestor de descargas del sistema: siguen aunque la app
 * se cierre, muestran el progreso en una notificación y se reanudan solas si se corta la conexión.
 * Al terminar o fallar se avisa con una notificación propia (DownloadNotifier).
 * Los ficheros van a la carpeta privada de la app (Android/data/com.davplayer.app/files/Descargas).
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
        val systemID: Long? = null,
    ) {
        val id: String get() = file.id
        val fraction: Double get() = if (totalBytes > 0) bytesWritten.toDouble() / totalBytes else 0.0
    }

    var records by mutableStateOf<Map<String, Record>>(emptyMap())
        private set

    private lateinit var context: Context
    private val manager by lazy { context.getSystemService(DownloadManager::class.java) }
    private var poller: Job? = null

    val directory: File
        get() = File(context.getExternalFilesDir(null) ?: context.filesDir, "Descargas").apply { mkdirs() }

    fun init(context: Context) {
        this.context = context.applicationContext
        records = Storage.load<Map<String, Record>>("downloads.json") ?: emptyMap()
        // Ficheros completados que ya no existen → fuera.
        records = records.filterValues { it.state != State.COMPLETED || File(directory, it.relativePath).exists() }
        save()
        ensurePolling()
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

    // endregion

    // region Acciones

    fun download(lf: LibraryFile, item: LibraryItem) {
        val file = lf.file
        val existing = records[file.id]
        if (existing?.state == State.COMPLETED || existing?.state == State.DOWNLOADING) return
        val folder = sanitize(item.displayName + (item.displayYear?.let { " ($it)" } ?: ""))
        val subtitle = lf.episode?.let { "T%02d · E%02d".format(lf.season ?: 1, it) }
        val record = Record(
            file = file, itemID = item.id, title = item.displayName, subtitle = subtitle,
            posterURL = item.meta?.poster, relativePath = "$folder/${sanitize(file.fileName)}",
            state = State.QUEUED, totalBytes = file.size ?: 0,
        )
        put(record)
        start(record)
    }

    fun retry(record: Record) {
        start(record.copy(state = State.QUEUED, errorMessage = null, bytesWritten = 0))
    }

    fun delete(record: Record) {
        record.systemID?.let { runCatching { manager.remove(it) } }
        val f = File(directory, record.relativePath)
        f.delete()
        f.parentFile?.takeIf { it.list()?.isEmpty() == true }?.delete()
        records = records - record.id
        save()
    }

    // endregion

    private fun start(record: Record) {
        val client = Library.client(record.file.serverID)
        if (client == null) {
            put(record.copy(state = State.FAILED, errorMessage = "Servidor no encontrado")); return
        }
        if (Library.isPasswordMissing(record.file.serverID)) {
            put(record.copy(state = State.FAILED,
                errorMessage = "Falta la contraseña del servidor «${client.config.name}». Vuelve a escribirla en Ajustes."))
            return
        }
        val dest = File(directory, record.relativePath)
        dest.parentFile?.mkdirs()
        dest.delete()
        val request = DownloadManager.Request(Uri.parse(client.url(record.file.path).toString()))
            .addRequestHeader("Authorization", client.authorizationHeader)
            .setTitle(record.title + (record.subtitle?.let { " · $it" } ?: ""))
            .setDescription("DavPlayer")
            // Solo el progreso: el aviso de terminada/fallida lo da DownloadNotifier (con título y motivo)
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE)
            .setDestinationUri(Uri.fromFile(dest))
            .setAllowedOverMetered(true)
            .setAllowedOverRoaming(true)
        val id = manager.enqueue(request)
        put(record.copy(state = State.DOWNLOADING, systemID = id, errorMessage = null))
        ensurePolling()
    }

    private fun put(record: Record) {
        records = records + (record.id to record)
        save()
    }

    /** Consulta el estado al gestor del sistema mientras haya descargas activas. */
    private fun ensurePolling() {
        if (poller?.isActive == true) return
        poller = Library.scope.launch {
            while (isActive) {
                val active = records.values.filter { it.state == State.DOWNLOADING || it.state == State.QUEUED || it.state == State.PAUSED }
                if (active.isEmpty()) break
                val updates = withContext(Dispatchers.IO) { active.mapNotNull { query(it) } }
                applyUpdates(updates)
                delay(1000)
            }
        }
    }

    /** Aviso del sistema de que una descarga ha terminado (bien o mal), aunque la app estuviera cerrada. */
    fun refreshSystemDownload(systemID: Long) {
        val r = records.values.firstOrNull { it.systemID == systemID } ?: return
        query(r)?.let { applyUpdates(listOf(it)) }
    }

    /** Guarda los cambios de estado y notifica las descargas que acaban de terminar o fallar. */
    private fun applyUpdates(updates: List<Record>) {
        if (updates.isEmpty()) return
        val before = records
        records = records + updates.associateBy { it.id }
        save()
        for (u in updates) {
            val old = before[u.id]?.state
            val finished = u.state == State.COMPLETED || u.state == State.FAILED
            if (finished && old != u.state && old != State.COMPLETED) DownloadNotifier.notify(context, u)
        }
    }

    private fun query(r: Record): Record? {
        val id = r.systemID ?: return r.copy(state = State.FAILED, errorMessage = "Descarga interrumpida")
        manager.query(DownloadManager.Query().setFilterById(id)).use { c ->
            if (!c.moveToFirst()) {
                // El sistema ya no la tiene: si el fichero está entero, se da por completada.
                val f = File(directory, r.relativePath)
                return if (f.exists() && f.length() > 0 && (r.totalBytes == 0L || f.length() >= r.totalBytes))
                    r.copy(state = State.COMPLETED, bytesWritten = f.length(), totalBytes = maxOf(r.totalBytes, f.length()))
                else r.copy(state = State.FAILED, errorMessage = "Descarga cancelada")
            }
            val status = c.getInt(c.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
            val written = c.getLong(c.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
            val total = c.getLong(c.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES)).takeIf { it > 0 } ?: r.totalBytes
            val reason = c.getInt(c.getColumnIndexOrThrow(DownloadManager.COLUMN_REASON))
            val updated = when (status) {
                DownloadManager.STATUS_SUCCESSFUL -> r.copy(state = State.COMPLETED, bytesWritten = total, totalBytes = total, errorMessage = null)
                DownloadManager.STATUS_FAILED -> r.copy(state = State.FAILED, errorMessage = failureMessage(reason), systemID = null)
                    .also { manager.remove(id) }
                DownloadManager.STATUS_PAUSED -> r.copy(state = State.PAUSED, bytesWritten = written, totalBytes = total, errorMessage = pausedMessage(reason))
                else -> r.copy(state = State.DOWNLOADING, bytesWritten = written, totalBytes = total, errorMessage = null)
            }
            return updated.takeIf { it != r }
        }
    }

    private fun failureMessage(reason: Int): String = when (reason) {
        401, 403 -> "El servidor ha rechazado el usuario o la contraseña (HTTP $reason). Revísalos en Ajustes."
        in 400..599 -> "Error del servidor (HTTP $reason)"
        DownloadManager.ERROR_INSUFFICIENT_SPACE -> "No hay espacio suficiente en el teléfono"
        DownloadManager.ERROR_TOO_MANY_REDIRECTS -> "Demasiadas redirecciones"
        DownloadManager.ERROR_CANNOT_RESUME -> "No se pudo reanudar la descarga"
        else -> "La descarga ha fallado (código $reason)"
    }

    private fun pausedMessage(reason: Int): String? = when (reason) {
        DownloadManager.PAUSED_WAITING_FOR_NETWORK -> "Esperando conexión…"
        DownloadManager.PAUSED_WAITING_TO_RETRY -> "Reintentando…"
        DownloadManager.PAUSED_QUEUED_FOR_WIFI -> "Esperando Wi-Fi…"
        else -> null
    }

    private fun save() {
        val snapshot = records
        Library.scope.launch(Storage.io) { Storage.save(snapshot, "downloads.json") }
    }

    fun sanitize(name: String): String = name.replace(Regex("""[/\\:?%*|"<>]"""), "_")
}

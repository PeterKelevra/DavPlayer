package com.davplayer.app.data

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.davplayer.core.CinemetaClient
import com.davplayer.core.LibraryBuilder
import com.davplayer.core.LibraryFile
import com.davplayer.core.LibraryItem
import com.davplayer.core.MatchOverride
import com.davplayer.core.MediaFile
import com.davplayer.core.MediaKind
import com.davplayer.core.ServerConfig
import com.davplayer.core.WebDavClient
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable

@Serializable
data class PlaybackProgress(
    /** Segundos. */
    val position: Double,
    val duration: Double,
    val updatedAt: Long,
) {
    val fraction: Double get() = if (duration > 0) minOf(1.0, position / duration) else 0.0
    val isWatched: Boolean get() = fraction > 0.92
}

/** Estado global: servidores configurados, catálogo y progreso de reproducción. */
object Library {
    var servers by mutableStateOf<List<ServerConfig>>(emptyList())
        private set
    var items by mutableStateOf<List<LibraryItem>>(emptyList())
        private set
    var lastScan by mutableStateOf<Long?>(null)
        private set
    /** Progreso por id de fichero (para "continuar viendo"). */
    var progress by mutableStateOf<Map<String, PlaybackProgress>>(emptyMap())
        private set
    /** Mapeos manuales de identificación (claves MatchOverride.fileKey / groupKey). */
    var overrides by mutableStateOf<Map<String, MatchOverride>>(emptyMap())
        private set

    var isScanning by mutableStateOf(false)
        private set
    var scanStatus by mutableStateOf("")
        private set
    var lastError by mutableStateOf<String?>(null)
        private set

    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /** El mismo servidor añadido dos veces (misma URL y usuario) cuenta como uno al quitar duplicados. */
    private fun serverKey(serverID: String): String =
        servers.firstOrNull { it.id == serverID }?.let { "${it.baseURL.toString().lowercase().trimEnd('/')}|${it.username}" } ?: serverID
    private val cinemeta = CinemetaClient()

    @Serializable
    private data class LibraryCache(val items: List<LibraryItem>, val lastScan: Long? = null)

    fun load() {
        servers = Storage.load<List<ServerConfig>>("servers.json") ?: emptyList()
        val cache = Storage.load<LibraryCache>("library.json")
        items = cache?.items ?: emptyList()
        lastScan = cache?.lastScan
        progress = Storage.load<Map<String, PlaybackProgress>>("progress.json") ?: emptyMap()
        overrides = Storage.load<Map<String, MatchOverride>>("overrides.json") ?: emptyMap()
    }

    // region Consultas

    val movies: List<LibraryItem> get() = items.filter { it.kind == MediaKind.MOVIE }
    val series: List<LibraryItem> get() = items.filter { it.kind == MediaKind.SERIES }

    fun item(id: String): LibraryItem? = items.firstOrNull { it.id == id }

    fun itemContaining(fileID: String): LibraryItem? = items.firstOrNull { i -> i.files.any { it.id == fileID } }

    val continueWatching: List<Pair<LibraryItem, LibraryFile>>
        get() {
            val byFile = HashMap<String, Pair<LibraryItem, LibraryFile>>()
            for (item in items) for (f in item.files) byFile.putIfAbsent(f.id, item to f)
            return progress.entries
                .filter { !it.value.isWatched && it.value.position > 60 }
                .sortedByDescending { it.value.updatedAt }
                .mapNotNull { byFile[it.key] }
                .take(20)
        }

    /** true si no hay contraseña guardada para el servidor. */
    fun isPasswordMissing(serverID: String): Boolean = Credentials.get(serverID).isNullOrEmpty()

    fun client(serverID: String): WebDavClient? {
        val server = servers.firstOrNull { it.id == serverID } ?: return null
        return WebDavClient(server, Credentials.get(server.id) ?: "")
    }

    /** URL remota con credenciales embebidas (para libVLC y VLC externo). */
    fun streamURL(file: MediaFile): String? = client(file.serverID)?.authenticatedURL(file.path)?.toString()

    // endregion

    // region Servidores

    /** Guarda el servidor. Devuelve false si la contraseña no se pudo guardar. */
    fun saveServer(server: ServerConfig, password: String?): Boolean {
        val saved = password?.let { Credentials.set(it, server.id) } ?: true
        servers = if (servers.any { it.id == server.id }) servers.map { if (it.id == server.id) server else it }
        else servers + server
        Storage.save(servers, "servers.json")
        return saved
    }

    fun deleteServer(server: ServerConfig) {
        servers = servers.filter { it.id != server.id }
        Credentials.delete(server.id)
        Storage.save(servers, "servers.json")
        items = items.mapNotNull { item ->
            val files = item.files.filter { it.file.serverID != server.id }
            if (files.isEmpty()) null else item.copy(files = files)
        }
        saveLibrary()
    }

    suspend fun testConnection(server: ServerConfig, password: String): Int =
        WebDavClient(server, password).list(server.rootPaths.firstOrNull() ?: "/").size

    // endregion

    // region Escaneo

    fun refreshIfStale() {
        if (servers.isEmpty()) return
        val last = lastScan
        if (last != null && System.currentTimeMillis() - last < 60 * 60 * 1000) return
        scope.launch { scan() }
    }

    suspend fun scan() {
        if (isScanning) return
        isScanning = true
        lastError = null
        try {
            val files = ArrayList<MediaFile>()
            for (server in servers) {
                val client = client(server.id) ?: continue
                scanStatus = "Explorando ${server.name}…"
                val previous = items.flatMap { it.files }.map { it.file }.filter { it.serverID == server.id }
                try {
                    val result = client.scanVideos(server.rootPaths) { folders ->
                        scope.launch { scanStatus = "Explorando ${server.name}… $folders carpetas" }
                    }
                    files += result.files
                    if (result.failedFolders.isNotEmpty()) {
                        // De las carpetas que no se pudieron leer se conserva lo que ya se conocía
                        val prefixes = result.failedFolders.map { WebDavClient.normalize(it) + "/" }
                        val found = result.files.map { it.id }.toHashSet()
                        files += previous.filter { f ->
                            f.id !in found && prefixes.any { WebDavClient.normalize(f.path).startsWith(it) }
                        }
                        val n = result.failedFolders.size
                        lastError = "${server.name}: no se ${if (n == 1) "pudo" else "pudieron"} leer $n " +
                            "${if (n == 1) "carpeta" else "carpetas"} (${result.firstError ?: "error"}). Vuelve a escanear más tarde."
                    }
                } catch (e: Exception) {
                    if (e is kotlinx.coroutines.CancellationException) throw e
                    lastError = "${server.name}: ${e.message}"
                    // Si falla el servidor entero, conservamos sus ficheros anteriores.
                    files += previous
                }
            }
            // Los ficheros descargados siguen en el catálogo aunque desaparezcan del WebDAV.
            val known = files.map { it.id }.toHashSet()
            files += items.flatMap { it.files }.map { it.file }
                .filter { it.id !in known && Downloads.isDownloaded(it) }

            scanStatus = "Buscando información…"
            val previous = items
            val built = withContext(Dispatchers.Default) {
                LibraryBuilder().build(LibraryBuilder.dedupe(files, ::serverKey) { Downloads.isDownloaded(it) }, previous, cinemeta, overrides) { done, total ->
                    scope.launch { scanStatus = "Buscando información… $done/$total" }
                }
            }
            items = built
            lastScan = System.currentTimeMillis()
            saveLibrary()
        } finally {
            isScanning = false
            scanStatus = ""
        }
    }

    // endregion

    // region Identificación manual

    /**
     * Asocia un mapeo manual a [files] (por defecto, todos los del elemento). Si se aplica a todos,
     * también se asocia a su nombre detectado para que los ficheros nuevos lo hereden.
     * Devuelve el id del elemento en el que acaban esos ficheros.
     */
    suspend fun setOverride(
        item: LibraryItem, files: List<LibraryFile>?, title: String, year: Int?, kind: MediaKind, imdbID: String?,
    ): String? {
        val scope = files ?: item.files
        val whole = scope.map { it.id }.toSet() == item.files.map { it.id }.toSet()
        val override = MatchOverride(title, year, kind, imdbID)
        val map = overrides.toMutableMap()
        removeKeys(map, scope, if (whole) item.matchKeys.orEmpty() else emptyList())
        scope.forEach { map[MatchOverride.fileKey(it.id)] = override }
        if (whole) item.matchKeys.orEmpty().forEach { map[MatchOverride.groupKey(it)] = override }
        overrides = map
        Storage.save(overrides, "overrides.json")
        rebuild()
        return scope.firstOrNull()?.let { itemContaining(it.id)?.id }
    }

    /** Vuelve a la identificación automática. */
    suspend fun clearOverride(item: LibraryItem, files: List<LibraryFile>?): String? {
        val scope = files ?: item.files
        val whole = scope.map { it.id }.toSet() == item.files.map { it.id }.toSet()
        val map = overrides.toMutableMap()
        removeKeys(map, scope, if (whole) item.matchKeys.orEmpty() else emptyList())
        overrides = map
        Storage.save(overrides, "overrides.json")
        rebuild()
        return scope.firstOrNull()?.let { itemContaining(it.id)?.id }
    }

    /** Mapeo que afecta a un fichero concreto (propio o heredado de su nombre detectado). */
    fun override(file: LibraryFile, item: LibraryItem): MatchOverride? =
        overrides[MatchOverride.fileKey(file.id)]
            ?: item.matchKeys.orEmpty().firstNotNullOfOrNull { overrides[MatchOverride.groupKey(it)] }

    private fun removeKeys(map: MutableMap<String, MatchOverride>, files: List<LibraryFile>, groupKeys: List<String>) {
        files.forEach { map.remove(MatchOverride.fileKey(it.id)) }
        groupKeys.forEach { map.remove(MatchOverride.groupKey(it)) }
    }

    /** Recalcula el catálogo con los ficheros conocidos (sin volver a explorar el WebDAV). */
    suspend fun rebuild() {
        val files = items.flatMap { it.files }.map { it.file }
        val previous = items
        val currentOverrides = overrides
        items = withContext(Dispatchers.Default) { LibraryBuilder().build(files, previous, cinemeta, currentOverrides) }
        saveLibrary()
    }

    suspend fun search(query: String, kind: MediaKind): List<CinemetaClient.SearchResult> =
        runCatching { cinemeta.search(query, kind) }.getOrDefault(emptyList())

    private fun saveLibrary() {
        val snapshot = LibraryCache(items, lastScan)
        scope.launch(Storage.io) { Storage.save(snapshot, "library.json") }
    }

    // endregion

    // region Progreso

    fun updateProgress(fileID: String, position: Double, duration: Double) {
        if (duration <= 0) return
        progress = progress + (fileID to PlaybackProgress(position, duration, System.currentTimeMillis()))
        val snapshot = progress
        scope.launch(Storage.io) { Storage.save(snapshot, "progress.json") }
    }

    fun markWatched(fileID: String, watched: Boolean) {
        progress = if (watched) {
            val d = progress[fileID]?.duration ?: 1.0
            progress + (fileID to PlaybackProgress(d, d, System.currentTimeMillis()))
        } else progress - fileID
        Storage.save(progress, "progress.json")
    }

    // endregion
}

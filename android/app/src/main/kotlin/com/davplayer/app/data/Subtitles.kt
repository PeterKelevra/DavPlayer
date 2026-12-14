package com.davplayer.app.data

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.davplayer.core.Http
import com.davplayer.core.LibraryFile
import com.davplayer.core.LibraryItem
import com.davplayer.core.SubtitleClient
import com.davplayer.core.SubtitleLanguage
import com.davplayer.core.SubtitleResult
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.Request
import java.io.File
import java.io.IOException
import java.security.MessageDigest

/** Subtítulos descargados, guardados para cada fichero de vídeo (sirven también sin conexión). */
object Subtitles {
    @Serializable
    data class Saved(
        /** id del subtítulo en OpenSubtitles. */
        val id: String,
        val lang: String,
        val name: String,
        /** Relativo a la carpeta de subtítulos. */
        val fileName: String,
    ) {
        val language: SubtitleLanguage? get() = SubtitleLanguage.from(lang)
    }

    @Serializable
    private data class State(
        val saved: Map<String, List<Saved>> = emptyMap(),
        val selected: Map<String, String> = emptyMap(),
        val delays: Map<String, Double> = emptyMap(),
    )

    /** fileID → subtítulos descargados. */
    var saved by mutableStateOf<Map<String, List<Saved>>>(emptyMap())
        private set
    /** fileID → último subtítulo elegido (se activa solo al reproducir). */
    var selected by mutableStateOf<Map<String, String>>(emptyMap())
        private set
    /** fileID → desfase en segundos (+ = aparecen más tarde). */
    var delays by mutableStateOf<Map<String, Double>>(emptyMap())
        private set

    private val client = SubtitleClient()
    val directory: File get() = File(Storage.dir, "Subtitulos").apply { mkdirs() }

    fun load() {
        val s = Storage.load<State>("subtitles.json") ?: State()
        saved = s.saved; selected = s.selected; delays = s.delays
    }

    fun delay(fileID: String): Double = delays[fileID] ?: 0.0

    fun setDelay(seconds: Double, fileID: String) {
        delays = if (seconds == 0.0) delays - fileID else delays + (fileID to seconds)
        persist()
    }

    suspend fun search(item: LibraryItem, file: LibraryFile): List<SubtitleResult> {
        val imdbID = item.meta?.imdbID ?: return emptyList()
        return if (file.episode != null) client.search(imdbID, file.season ?: 1, file.episode)
        else client.search(imdbID)
    }

    fun savedFor(fileID: String): List<Saved> = saved[fileID].orEmpty()

    fun localFile(sub: Saved): File = File(directory, sub.fileName)

    fun selectedFor(fileID: String): Saved? = selected[fileID]?.let { id -> saved[fileID]?.firstOrNull { it.id == id } }

    /** Descarga (o reutiliza) un subtítulo y lo marca como elegido para ese vídeo. */
    suspend fun download(result: SubtitleResult, fileID: String): Saved {
        saved[fileID]?.firstOrNull { it.id == result.id }?.takeIf { localFile(it).exists() }?.let {
            select(it.id, fileID)
            return it
        }
        val safeID = result.id.replace(Regex("[^A-Za-z0-9_-]"), "_")
        val fileName = "${hash(fileID)}-${result.lang}-$safeID.srt"
        withContext(Dispatchers.IO) {
            Http.client.newCall(Request.Builder().url(result.url).build()).execute().use { r ->
                if (!r.isSuccessful) throw IOException("HTTP ${r.code}")
                File(directory, fileName).writeBytes(r.body?.bytes() ?: ByteArray(0))
            }
        }
        val sub = Saved(result.id, result.lang, result.displayName, fileName)
        saved = saved + (fileID to (savedFor(fileID) + sub))
        select(sub.id, fileID)
        return sub
    }

    fun select(subtitleID: String?, fileID: String) {
        selected = if (subtitleID == null) selected - fileID else selected + (fileID to subtitleID)
        persist()
    }

    fun delete(sub: Saved, fileID: String) {
        localFile(sub).delete()
        saved = saved + (fileID to savedFor(fileID).filter { it.id != sub.id })
        if (selected[fileID] == sub.id) selected = selected - fileID
        persist()
    }

    private fun hash(s: String): String =
        MessageDigest.getInstance("SHA-1").digest(s.toByteArray()).joinToString("") { "%02x".format(it) }.take(16)

    private fun persist() = Storage.save(State(saved, selected, delays), "subtitles.json")
}

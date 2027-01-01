package com.davplayer.app.player

import android.content.Context
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.davplayer.app.data.Downloads
import com.davplayer.app.data.Library
import com.davplayer.app.data.Subtitles
import com.davplayer.app.ui.isTelevision
import com.davplayer.core.LibraryFile
import com.davplayer.core.LibraryItem
import org.videolan.libvlc.LibVLC
import org.videolan.libvlc.Media
import org.videolan.libvlc.MediaPlayer
import org.videolan.libvlc.interfaces.IMedia
import org.videolan.libvlc.util.VLCVideoLayout
import java.io.File
import kotlin.math.roundToLong

data class TrackOption(val id: Int, val name: String)

/**
 * Opciones de libVLC. En la tele el audio sale por OpenSL ES: con AudioTrack, VLC abría las pistas
 * 5.1 (E-AC3, AC3…) como 5.1 directo por HDMI y, si la tele no lo admite, no se oía nada.
 * OpenSL ES mezcla siempre a estéreo a través del mezclador de Android, como en el móvil.
 */
private fun vlcOptions(context: Context): ArrayList<String> {
    val options = arrayListOf("--http-reconnect", "--audio-time-stretch")
    if (context.isTelevision()) options += "--aout=opensles"
    return options
}

private val softwareDecoded = setOf("avi", "divx", "mpg", "mpeg", "wmv", "flv")

/** Envuelve el MediaPlayer de libVLC y expone su estado a Compose. */
class PlayerModel(context: Context, val item: LibraryItem, val file: LibraryFile, private val fromStart: Boolean) {
    private val libVLC = LibVLC(context, vlcOptions(context))
    private val player = MediaPlayer(libVLC)

    var isPlaying by mutableStateOf(false); private set
    var isBuffering by mutableStateOf(true); private set
    /** Milisegundos. */
    var time by mutableLongStateOf(0L); private set
    var length by mutableLongStateOf(0L); private set
    var error by mutableStateOf<String?>(null); private set
    var ended by mutableStateOf(false); private set

    var audioTracks by mutableStateOf<List<TrackOption>>(emptyList()); private set
    var subtitleTracks by mutableStateOf<List<TrackOption>>(emptyList()); private set
    var currentAudio by mutableIntStateOf(-1); private set
    var currentSubtitle by mutableIntStateOf(-1); private set
    /** Segundos (+ = los subtítulos aparecen más tarde). */
    var subtitleDelay by mutableDoubleStateOf(Subtitles.delay(file.id)); private set
    var rate by mutableFloatStateOf(1f); private set
    var fill by mutableStateOf(false); private set

    val isLocal: Boolean = Downloads.localFile(file.file) != null
    val title: String
        get() {
            val ep = file.episode ?: return item.displayName
            val name = item.meta?.episodes?.firstOrNull { it.season == (file.season ?: 1) && it.episode == ep }?.name
            return "${item.displayName} · T${file.season ?: 1}E$ep" + (name?.let { " · $it" } ?: "")
        }

    private var lastSaved = 0L
    private var attached = false
    private var subtitlesLoaded = false

    init {
        player.setEventListener { e ->
            when (e.type) {
                MediaPlayer.Event.Playing -> { isPlaying = true; isBuffering = false; applySubtitleDelay() }
                MediaPlayer.Event.Paused, MediaPlayer.Event.Stopped -> { isPlaying = false; saveProgress(force = true) }
                MediaPlayer.Event.Buffering -> isBuffering = e.buffering < 100f
                MediaPlayer.Event.TimeChanged -> {
                    if (time != e.timeChanged) time = e.timeChanged
                    if (isBuffering) isBuffering = false
                    saveProgress(force = false)
                }
                MediaPlayer.Event.LengthChanged -> if (length != e.lengthChanged) length = e.lengthChanged
                MediaPlayer.Event.ESAdded, MediaPlayer.Event.ESDeleted, MediaPlayer.Event.ESSelected -> refreshTracks()
                MediaPlayer.Event.Vout -> if (!subtitlesLoaded) { subtitlesLoaded = true; loadSavedSubtitles() }
                MediaPlayer.Event.EndReached -> {
                    Library.markWatched(file.id, true)
                    ended = true
                }
                MediaPlayer.Event.EncounteredError -> error = "No se ha podido reproducir el vídeo. Comprueba la conexión o prueba a abrirlo en VLC."
            }
        }
    }

    fun attach(layout: VLCVideoLayout) {
        if (attached) return
        attached = true
        player.attachViews(layout, null, true, false)
        val local = Downloads.localFile(file.file)
        val media = if (local != null) Media(libVLC, Uri.fromFile(local))
        else Media(libVLC, Uri.parse(Library.streamURL(file.file) ?: ""))
        // Aceleración por hardware para H.264/HEVC (imprescindible en 4K); los formatos antiguos
        // (XviD/DivX en AVI, MPEG…) salen con bloques en el decodificador del móvil → software.
        media.setHWDecoderEnabled(file.file.fileExtension !in softwareDecoded, false)
        media.addOption(":network-caching=${if (local != null) 300 else 3000}")
        val p = Library.progress[file.id]
        if (!fromStart && p != null && !p.isWatched && p.position > 30) {
            media.addOption(":start-time=${(p.position - 3).coerceAtLeast(0.0)}")
        }
        player.media = media
        media.release()
        player.play()
    }

    fun detach() {
        if (attached) player.detachViews()
        attached = false
    }

    fun togglePlay() {
        if (ended) { ended = false; player.time = 0; player.play(); return }
        if (player.isPlaying) player.pause() else player.play()
    }

    fun pause() { if (player.isPlaying) player.pause() }

    fun seek(ms: Long) {
        val target = ms.coerceIn(0, if (length > 0) length - 1000 else Long.MAX_VALUE)
        player.time = target
        time = target
    }

    fun skip(seconds: Int) = seek(time + seconds * 1000L)

    fun setAudio(id: Int) { player.audioTrack = id; currentAudio = id }

    fun setSubtitle(id: Int) { player.spuTrack = id; currentSubtitle = id }

    fun addSubtitle(f: File, select: Boolean = true) {
        player.addSlave(IMedia.Slave.Type.Subtitle, Uri.fromFile(f), select)
    }

    fun changeSubtitleDelay(seconds: Double) {
        val clamped = (Math.round(seconds.coerceIn(-60.0, 60.0) * 10) / 10.0)
        subtitleDelay = clamped
        Subtitles.setDelay(clamped, file.id)
        applySubtitleDelay()
    }

    fun adjustSubtitleDelay(by: Double) = changeSubtitleDelay(subtitleDelay + by)

    private fun applySubtitleDelay() {
        player.spuDelay = (subtitleDelay * 1_000_000).roundToLong()
    }

    fun updateRate(r: Float) { player.rate = r; rate = r }

    fun toggleFill() {
        fill = !fill
        player.videoScale = if (fill) MediaPlayer.ScaleType.SURFACE_FILL else MediaPlayer.ScaleType.SURFACE_BEST_FIT
    }

    private fun refreshTracks() {
        val audio = player.audioTracks?.map { TrackOption(it.id, if (it.id == -1) "Desactivado" else trackName(it.name, it.id)) }.orEmpty()
        val subs = player.spuTracks?.map { TrackOption(it.id, if (it.id == -1) "Desactivados" else trackName(it.name, it.id)) }.orEmpty()
        if (audio != audioTracks) audioTracks = audio
        if (subs != subtitleTracks) subtitleTracks = subs
        if (currentAudio != player.audioTrack) currentAudio = player.audioTrack
        if (currentSubtitle != player.spuTrack) currentSubtitle = player.spuTrack
    }

    /** libVLC nombra en inglés las pistas sin título ("Track 1"). */
    private fun trackName(name: String?, id: Int): String {
        // Subtítulos descargados: mostrar idioma y release en vez de la ruta del fichero.
        Subtitles.savedFor(file.id).firstOrNull { name?.contains(it.fileName.substringBeforeLast('.')) == true }?.let {
            return (it.language?.displayName ?: it.lang) + " · " + it.name
        }
        return name?.replace(Regex("^Track (\\d+)"), "Pista $1")?.ifBlank { null } ?: "Pista $id"
    }

    /** Añade los subtítulos descargados antes para este vídeo y activa el último elegido. */
    private fun loadSavedSubtitles() {
        val selected = Subtitles.selectedFor(file.id)
        Subtitles.savedFor(file.id).forEach { sub ->
            val f = Subtitles.localFile(sub)
            if (f.exists()) addSubtitle(f, select = sub.id == selected?.id)
        }
        applySubtitleDelay()
    }

    fun saveProgress(force: Boolean) {
        val now = System.currentTimeMillis()
        if (!force && now - lastSaved < 10_000) return
        if (length <= 0 || time <= 0) return
        lastSaved = now
        Library.updateProgress(file.id, time / 1000.0, length / 1000.0)
    }

    fun release() {
        saveProgress(force = true)
        player.setEventListener(null)
        player.stop()
        detach()
        player.release()
        libVLC.release()
    }
}

package com.davplayer.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient

/** Subtítulo disponible online. */
@Serializable
data class SubtitleResult(
    val id: String,
    val url: String,
    /** Código tal como lo da OpenSubtitles ("spa", "eng"…). */
    val lang: String,
    val fileName: String? = null,
    val release: String? = null,
) {
    val language: SubtitleLanguage? get() = SubtitleLanguage.from(lang)
    val displayName: String get() = release ?: fileName ?: "Subtítulo $id"
}

/** Idiomas que se buscan (decisión de producto: solo español e inglés). */
enum class SubtitleLanguage(val displayName: String, val sortOrder: Int) {
    SPANISH("Español", 0),
    LATIN_SPANISH("Español (Latinoamérica)", 1),
    ENGLISH("Inglés", 2);

    companion object {
        fun from(code: String): SubtitleLanguage? = when (code.lowercase()) {
            "spa", "es" -> SPANISH
            "spl", "spn", "ea", "es-419" -> LATIN_SPANISH
            "eng", "en" -> ENGLISH
            else -> null
        }
    }
}

/** Busca subtítulos en el addon público de OpenSubtitles para Stremio (sin API key). */
class SubtitleClient(
    private val base: HttpUrl = "https://opensubtitles-v3.strem.io".toHttpUrl(),
    private val http: OkHttpClient = Http.client,
) {
    suspend fun search(imdbID: String, season: Int? = null, episode: Int? = null): List<SubtitleResult> =
        withContext(Dispatchers.IO) {
            val path = if (season != null && episode != null) "subtitles/series/$imdbID:$season:$episode.json"
            else "subtitles/movie/$imdbID.json"
            parse(http.getString(base.newBuilder().addPathSegments(path).build()))
        }

    companion object {
        fun parse(json: String): List<SubtitleResult> {
            val subs = ((Json.parseToJsonElement(json) as? JsonObject)?.get("subtitles") as? JsonArray).orEmpty()
            val seen = HashSet<String>()
            return subs.mapNotNull { r ->
                val url = r.str("url") ?: return@mapNotNull null
                val lang = r.str("lang") ?: return@mapNotNull null
                if (SubtitleLanguage.from(lang) == null) return@mapNotNull null
                val id = r.str("id") ?: url
                if (!seen.add(id)) return@mapNotNull null
                SubtitleResult(id, url, lang, r.str("subtitleFileName"), r.str("movieReleaseName"))
            }.sortedBy { it.language?.sortOrder ?: 9 }
        }
    }
}

/** Envío a VLC para Android (única app externa por decisión de producto). */
object ExternalPlayer {
    const val VLC_PACKAGE = "org.videolan.vlc"
}

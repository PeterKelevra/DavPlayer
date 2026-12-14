package com.davplayer.core

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import java.time.Instant
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs

internal fun JsonElement?.str(key: String): String? =
    ((this as? JsonObject)?.get(key) as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotEmpty() }

internal fun JsonElement?.int(key: String): Int? =
    ((this as? JsonObject)?.get(key) as? JsonPrimitive)?.let { it.intOrNull ?: it.contentOrNull?.toIntOrNull() }

internal fun JsonElement?.strings(key: String): List<String>? =
    ((this as? JsonObject)?.get(key) as? JsonArray)?.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }

internal fun OkHttpClient.getString(url: HttpUrl): String {
    newCall(Request.Builder().url(url).build()).execute().use { r ->
        if (!r.isSuccessful) throw java.io.IOException("HTTP ${r.code}")
        return r.body?.string().orEmpty()
    }
}

/**
 * Cliente de Cinemeta (addon de metadatos público de Stremio, basado en IMDb).
 * No requiere API key. Los textos vienen en inglés.
 */
class CinemetaClient(
    private val base: HttpUrl = "https://v3-cinemeta.strem.io".toHttpUrl(),
    private val http: OkHttpClient = Http.client,
) {
    data class SearchResult(
        val id: String,
        val name: String,
        val releaseInfo: String? = null,
        val poster: String? = null,
        val type: String? = null,
    )

    private val metaCache = ConcurrentHashMap<String, TitleMeta>()

    suspend fun search(query: String, kind: MediaKind): List<SearchResult> = withContext(Dispatchers.IO) {
        val url = base.newBuilder()
            .addPathSegments("catalog/${kind.raw}/top")
            .addPathSegment("search=$query.json")
            .build()
        val root = Json.parseToJsonElement(http.getString(url))
        ((root as? JsonObject)?.get("metas") as? JsonArray).orEmpty().mapNotNull { m ->
            val id = m.str("id") ?: m.str("imdb_id") ?: return@mapNotNull null
            SearchResult(id, m.str("name") ?: return@mapNotNull null, m.str("releaseInfo"), m.str("poster"), m.str("type"))
        }
    }

    suspend fun meta(imdbID: String, kind: MediaKind): TitleMeta {
        metaCache[imdbID]?.let { return it }
        val meta = withContext(Dispatchers.IO) {
            val url = base.newBuilder().addPathSegments("meta/${kind.raw}").addPathSegment("$imdbID.json").build()
            val root = Json.parseToJsonElement(http.getString(url))
            val m = (root as? JsonObject)?.get("meta") ?: throw java.io.IOException("Sin metadatos")
            toTitleMeta(m, kind, imdbID)
        }
        metaCache[imdbID] = meta
        return meta
    }

    /** Busca el mejor candidato para un título/año y devuelve sus metadatos completos. */
    suspend fun match(title: String, year: Int?, kind: MediaKind): TitleMeta? {
        var results = search(title, kind)
        if (results.isEmpty() && kind == MediaKind.MOVIE && year != null) {
            results = search("$title $year", kind)
        }
        val best = pickBest(results, title, year) ?: return null
        return meta(best.id, kind)
    }

    companion object {
        fun pickBest(results: List<SearchResult>, title: String, year: Int?): SearchResult? {
            val key = FilenameParser.normalizedKey(title)
            fun score(r: SearchResult, index: Int): Int {
                var s = 100 - index * 5 // Cinemeta ya ordena por relevancia/popularidad
                val rKey = FilenameParser.normalizedKey(r.name)
                if (rKey == key) s += 100 else if (rKey.startsWith(key) || key.startsWith(rKey)) s += 30
                val start = r.releaseInfo?.take(4)?.toIntOrNull()
                if (year != null && start != null) {
                    val diff = abs(start - year)
                    s += when (diff) { 0 -> 80; 1 -> 40; else -> -diff * 10 }
                }
                return s
            }
            return results.withIndex().maxByOrNull { score(it.value, it.index) }?.value
        }

        internal fun toTitleMeta(m: JsonElement, kind: MediaKind, fallbackID: String): TitleMeta {
            val videos = ((m as? JsonObject)?.get("videos") as? JsonArray).orEmpty()
            val episodes = videos.mapNotNull { v ->
                val s = v.int("season") ?: return@mapNotNull null
                val e = v.int("episode") ?: v.int("number") ?: return@mapNotNull null
                EpisodeMeta(
                    season = s, episode = e,
                    name = v.str("name") ?: v.str("title"),
                    overview = v.str("overview") ?: v.str("description"),
                    thumbnail = v.str("thumbnail"),
                    released = v.str("released")?.let { runCatching { Instant.parse(it).toEpochMilli() }.getOrNull() },
                )
            }.sortedWith(compareBy({ it.season }, { it.episode }))
            return TitleMeta(
                imdbID = m.str("imdb_id") ?: m.str("id") ?: fallbackID,
                kind = kind,
                name = m.str("name") ?: fallbackID,
                year = m.str("releaseInfo") ?: m.str("year"),
                // Póster en tamaño medio en vez del "small" por defecto.
                poster = m.str("poster")?.replace("/poster/small/", "/poster/medium/"),
                background = m.str("background"),
                logo = m.str("logo"),
                description = m.str("description"),
                genres = m.strings("genres") ?: m.strings("genre") ?: emptyList(),
                imdbRating = m.str("imdbRating"),
                runtime = m.str("runtime"),
                cast = m.strings("cast") ?: emptyList(),
                episodes = episodes,
            )
        }
    }
}

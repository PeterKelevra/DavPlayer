package com.davplayer.core

import kotlinx.serialization.Serializable
import java.util.UUID

/** Configuración de un servidor WebDAV (Real-Debrid, Zurg, rclone, NAS…). */
@Serializable
data class ServerConfig(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    /** URL base, p. ej. https://dav.real-debrid.com */
    val baseURL: String,
    val username: String,
    /** Carpetas a escanear, relativas a la base. */
    val rootPaths: List<String> = listOf("/"),
)

/** Un elemento devuelto por PROPFIND. */
data class DavItem(
    /** Ruta absoluta en el servidor, decodificada. */
    val path: String,
    val isDirectory: Boolean,
    val size: Long? = null,
    /** Milisegundos desde 1970. */
    val modified: Long? = null,
    val contentType: String? = null,
) {
    val name: String
        get() = path.trimEnd('/').substringAfterLast('/').ifEmpty { path }
}

/** Un fichero de vídeo descubierto en el WebDAV. */
@Serializable
data class MediaFile(
    val serverID: String,
    val path: String,
    val size: Long? = null,
    val modified: Long? = null,
) {
    val id: String get() = "$serverID|$path"
    val fileName: String get() = path.substringAfterLast('/')
    val parentFolderName: String
        get() {
            val parent = path.substringBeforeLast('/', "")
            return if (parent.isEmpty()) "/" else parent.substringAfterLast('/')
        }
    val fileExtension: String get() = fileName.substringAfterLast('.', "").lowercase()
}

@Serializable
enum class MediaKind(val raw: String) {
    @kotlinx.serialization.SerialName("movie") MOVIE("movie"),
    @kotlinx.serialization.SerialName("series") SERIES("series"),
}

/** Metadatos de un título obtenidos de Cinemeta. */
@Serializable
data class TitleMeta(
    val imdbID: String,
    val kind: MediaKind,
    val name: String,
    val year: String? = null,
    val poster: String? = null,
    val background: String? = null,
    val logo: String? = null,
    val description: String? = null,
    val genres: List<String> = emptyList(),
    val imdbRating: String? = null,
    val runtime: String? = null,
    val cast: List<String> = emptyList(),
    val episodes: List<EpisodeMeta> = emptyList(),
)

@Serializable
data class EpisodeMeta(
    val season: Int,
    val episode: Int,
    val name: String? = null,
    val overview: String? = null,
    val thumbnail: String? = null,
    val released: Long? = null,
)

/** Entrada del catálogo: un título con los ficheros que le corresponden. */
@Serializable
data class LibraryItem(
    /** imdbID si hay match; si no, "local:<clave>". */
    val id: String,
    val kind: MediaKind,
    val meta: TitleMeta? = null,
    val parsedTitle: String,
    val parsedYear: Int? = null,
    val files: List<LibraryFile>,
    val addedAt: Long,
    /** Claves de agrupación automática de sus ficheros (para asociar mapeos manuales). */
    val matchKeys: List<String>? = null,
    /** Identificación manual activa, si la hay. */
    val override: MatchOverride? = null,
) {
    val displayName: String get() = meta?.name ?: parsedTitle
    val displayYear: String? get() = meta?.year ?: parsedYear?.toString()
}

/**
 * Identificación manual: con qué nombre/año/tipo buscar los metadatos y, opcionalmente,
 * qué resultado concreto usar. Se respeta en cada escaneo.
 */
@Serializable
data class MatchOverride(
    val title: String,
    val year: Int? = null,
    val kind: MediaKind,
    /** Resultado elegido a mano; null = mejor coincidencia automática para [title]. */
    val imdbID: String? = null,
    val updatedAt: Long = System.currentTimeMillis(),
) {
    companion object {
        fun fileKey(fileID: String) = "file:$fileID"
        fun groupKey(key: String) = "group:$key"
    }
}

@Serializable
data class LibraryFile(
    val file: MediaFile,
    val season: Int? = null,
    val episode: Int? = null,
    val quality: String? = null,
) {
    val id: String get() = file.id
}

package com.davplayer.core

import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import java.util.concurrent.atomic.AtomicInteger

/** Agrupa los ficheros escaneados en películas y series y les asigna metadatos. */
class LibraryBuilder {
    data class Group(
        val key: String,
        val kind: MediaKind,
        val title: String,
        var year: Int?,
        val files: MutableList<LibraryFile>,
        /** Claves automáticas (sin mapeo) de los ficheros del grupo. */
        val naturalKeys: MutableSet<String> = mutableSetOf(),
        val override: MatchOverride? = null,
    )

    companion object {
        /**
         * Quita los ficheros repetidos: el mismo vídeo puede aparecer en varias carpetas del servidor
         * (en Real-Debrid, en /torrents y en /links si se ha reproducido). Mismo servidor, nombre y
         * tamaño = mismo fichero; dos servidores con la misma URL y usuario cuentan como el mismo
         * (`serverKey`). Se conserva la copia descargada (`preferred`), después la que no
         * está en /links y, si no, la de ruta más corta.
         */
        fun dedupe(
            files: List<MediaFile>,
            serverKey: (String) -> String = { it },
            preferred: (MediaFile) -> Boolean = { false },
        ): List<MediaFile> {
            val rank = compareBy<MediaFile>({ if (preferred(it)) 0 else 1 }, { if (it.path.startsWith("/links/", ignoreCase = true)) 1 else 0 }, { it.path.length })
            val best = HashMap<String, MediaFile>()
            for (f in files) {
                val size = f.size ?: continue
                val key = "${serverKey(f.serverID)}|${f.fileName.lowercase()}|$size"
                val prev = best[key]
                if (prev == null || rank.compare(f, prev) < 0) best[key] = f
            }
            val keep = best.values.toHashSet()
            return files.filter { it.size == null || it in keep }
        }

        fun naturalKey(kind: MediaKind, title: String, year: Int?): String =
            // Las películas se agrupan también por año (remakes con mismo título).
            "${kind.raw}|${FilenameParser.normalizedKey(title)}" + if (kind == MediaKind.MOVIE) "|${year ?: 0}" else ""
    }

    /** Paso 1 (sin red): agrupar por título normalizado + tipo, aplicando mapeos manuales. */
    fun group(files: List<MediaFile>, overrides: Map<String, MatchOverride> = emptyMap()): List<Group> {
        val groups = LinkedHashMap<String, Group>()
        for (file in files) {
            val p = FilenameParser.parse(file)
            val naturalKind = if (p.isEpisode) MediaKind.SERIES else MediaKind.MOVIE
            val natural = naturalKey(naturalKind, p.title, p.year)
            val override = overrides[MatchOverride.fileKey(file.id)] ?: overrides[MatchOverride.groupKey(natural)]

            val kind = override?.kind ?: naturalKind
            val title = override?.title ?: p.title
            val year = if (override != null) override.year else p.year
            val key = override?.let { "override|" + (it.imdbID ?: naturalKey(it.kind, it.title, it.year)) } ?: natural
            val lf = LibraryFile(file, p.season, p.episode, p.quality)
            val existing = groups[key]
            if (existing == null) {
                groups[key] = Group(key, kind, title, year, mutableListOf(lf), mutableSetOf(natural), override)
            } else {
                existing.files += lf
                existing.naturalKeys += natural
                if (existing.year == null && override == null) existing.year = p.year
            }
        }
        return groups.values.toList()
    }

    /**
     * Paso 2: resolver metadatos en Cinemeta. Reutiliza los matches previos ([previous]) para no
     * volver a consultar títulos conocidos. Fusiona grupos que resuelven al mismo imdbID.
     */
    suspend fun build(
        files: List<MediaFile>,
        previous: List<LibraryItem>,
        cinemeta: CinemetaClient,
        overrides: Map<String, MatchOverride> = emptyMap(),
        maxConcurrent: Int = 6,
        progress: ((Int, Int) -> Unit)? = null,
    ): List<LibraryItem> = coroutineScope {
        val groups = group(files, overrides)
        val known = HashMap<String, TitleMeta>()
        val byID = HashMap<String, TitleMeta>()
        val addedAt = HashMap<String, Long>()
        for (item in previous) {
            addedAt[item.id] = item.addedAt
            val meta = item.meta ?: continue
            byID[meta.imdbID] = meta
            val o = item.override
            if (o == null) {
                for (k in item.matchKeys ?: listOf(naturalKey(item.kind, item.parsedTitle, item.parsedYear))) known[k] = meta
            } else if (o.imdbID == null) {
                known["override|" + naturalKey(o.kind, o.title, o.year)] = meta
            }
        }

        val total = groups.size
        val done = AtomicInteger(0)
        val semaphore = Semaphore(maxConcurrent)
        val resolved = groups.map { g ->
            async {
                val meta = semaphore.withPermit {
                    val id = g.override?.imdbID
                    when {
                        id != null -> byID[id]?.takeIf { it.kind == g.kind }
                            ?: runCatching { cinemeta.meta(id, g.kind) }.getOrNull()
                        known[g.key] != null -> known[g.key]
                        else -> runCatching { cinemeta.match(g.title, g.year, g.kind) }.getOrNull()
                    }
                }
                progress?.invoke(done.incrementAndGet(), total)
                g to meta
            }
        }.awaitAll()

        val items = LinkedHashMap<String, LibraryItem>()
        val now = System.currentTimeMillis()
        for ((g, meta) in resolved) {
            val id = meta?.imdbID ?: "local:${g.key}"
            val existing = items[id]
            items[id] = if (existing != null) {
                existing.copy(
                    files = existing.files + g.files,
                    matchKeys = (existing.matchKeys.orEmpty().toSet() + g.naturalKeys).sorted(),
                    override = existing.override ?: g.override,
                )
            } else {
                LibraryItem(
                    id = id, kind = g.kind, meta = meta, parsedTitle = g.title, parsedYear = g.year,
                    files = g.files.toList(), addedAt = addedAt[id] ?: now,
                    matchKeys = g.naturalKeys.sorted(), override = g.override,
                )
            }
        }
        items.values.map { item ->
            item.copy(files = item.files.sortedWith(compareBy({ it.season ?: 0 }, { it.episode ?: 0 }, { it.file.path })))
        }.sortedWith(compareByDescending<LibraryItem> { it.addedAt }.thenBy { it.displayName })
    }
}

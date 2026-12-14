package com.davplayer.core

import java.text.Normalizer

/** Resultado de interpretar un nombre de fichero/carpeta de release. */
data class ParsedName(
    val title: String,
    val year: Int? = null,
    val season: Int? = null,
    val episode: Int? = null,
    val quality: String? = null,
    /** Parte de una película dividida en varios ficheros (CD1, comunidad2…). */
    val part: Int? = null,
) {
    val isEpisode: Boolean get() = episode != null
}

/**
 * Extrae título, año, temporada/episodio y calidad de nombres tipo
 * "The.Matrix.1999.1080p.BluRay.x264-GRP.mkv" o "Game.of.Thrones.S01E02.720p.mkv".
 * Port directo del FilenameParser de iOS (mismas expresiones y mismos tests).
 */
object FilenameParser {
    // \b de ICU (iOS) es Unicode; en la JVM es ASCII y en Android Unicode. Se emula para que
    // las tres plataformas se comporten igual.
    private const val W = "[\\p{L}\\p{N}_]"
    private const val B = "(?:(?<=$W)(?!$W)|(?<!$W)(?=$W))"

    private fun re(pattern: String) = Regex(pattern.replace("\\b", B), RegexOption.IGNORE_CASE)

    private val seRegex = re("""\bS(\d{1,2})[ ._-]?E(\d{1,3})""")
    private val xRegex = re("""\b(\d{1,2})x(\d{2,3})\b""")
    private val longRegex = re("""\b(?:season|temporada)[ ._-]*(\d{1,2})[ ._-]*(?:episode|episodio|cap[ií]tulo|cap)[ ._-]*(\d{1,3})""")
    private val capRegex = re("""\bcap[ ._-]?(\d)(\d{2})\b""")
    private val seasonOnlyRegex = re("""\b(?:S(\d{1,2})|(?:season|temporada)[ ._-]*(\d{1,2}))\b""")
    private val yearRegex = re("""(?:^|[ ._(\[-])((?:19|20)\d{2})(?:$|[ ._)\]-])""")
    private val qualityRegex = re("""\b(?:bd|m|hd)?(2160|1080|720|576|480)(?:p|i| ?px)?\b|\b(4k|uhd)\b""")
    private val domainRegex = re("""[\[(]?\b(?:www\.)?[a-z0-9-]+\.(?:com|net|org|info)\b[\])]?""")
    private val gluedPartRegex = re("""([a-z])(\d{1,2})((?:m|bd|hd)?(?:2160|1080|720|480)p?)\b""")
    private val partRegex = re("""\b(?:cd|disco?)[ ._-]?(\d{1,2})\b""")
    private val junkRegex = re("""\b(2160p|1080p|1080i|720p|576p|480p|4k|uhd|hdr10?|dv|dovi|bluray|blu-ray|bdrip|brrip|bdremux|remux|bd(?:2160|1080|720)|m(?:2160|1080|720)|microhd|\d{3,4} ?px|v\.? ?extendida|versi[oó]n extendida|web-?dl|webrip|web|hdtv|dvdrip|dvd|hdrip|x264|x265|h\.?264|h\.?265|hevc|avc|xvid|aac|ac3|eac3|dts|truehd|atmos|ddp?5\.1|10bit|proper|repack|extended|unrated|remastered|imax|multi|dual|castellano|spanish|latino|esp|subs?|vose|complete|completa)\b""")
    private val leadingTagRegex = Regex("""^\s*\[[^\]]*]\s*""")

    fun parse(rawName: String): ParsedName {
        var name = rawName
        if (VideoExtensions.isVideo(name)) name = name.substringBeforeLast('.')
        name = name.replace(leadingTagRegex, "")
        name = name.replace(domainRegex, " ")
        name = name.replace(gluedPartRegex, "$1 cd$2 $3")

        var season: Int? = null
        var episode: Int? = null
        var cut = name.length

        fun apply(m: MatchResult?): Boolean {
            if (m == null) return false
            season = m.groupValues[1].toInt()
            episode = m.groupValues[2].toInt()
            cut = minOf(cut, m.range.first)
            return true
        }

        if (!apply(seRegex.find(name)) && !apply(longRegex.find(name)) && !apply(xRegex.find(name))) {
            apply(capRegex.find(name))
        }
        seasonOnlyRegex.find(name)?.takeIf { it.range.first > 0 }?.let { m ->
            if (episode == null) {
                season = (m.groups[1] ?: m.groups[2])?.value?.toInt()
            }
            cut = minOf(cut, m.range.first)
        }

        // Año: el último año plausible antes del corte (evita "2001: A Space Odyssey" como año).
        var year: Int? = null
        val years = yearRegex.findAll(name).filter { it.groups[1]!!.range.first > 0 }.toList()
        val y = years.lastOrNull { it.groups[1]!!.range.first < cut } ?: (if (episode == null) years.lastOrNull() else null)
        if (y != null) {
            year = y.groupValues[1].toInt()
            cut = minOf(cut, y.range.first)
        }

        junkRegex.find(name)?.takeIf { it.range.first > 0 }?.let { cut = minOf(cut, it.range.first) }

        var part: Int? = null
        if (episode == null) {
            partRegex.find(name)?.takeIf { it.range.first > 0 }?.let {
                part = it.groupValues[1].toInt()
                cut = minOf(cut, it.range.first)
            }
        }

        var quality: String? = null
        qualityRegex.find(name)?.let { q ->
            val value = (q.groups[1] ?: q.groups[2])!!.value.lowercase()
            quality = if (value == "4k" || value == "uhd") "2160p" else value + "p"
        }

        val title = cleanTitle(name.substring(0, cut))
        return ParsedName(
            title = title.ifEmpty { cleanTitle(name) },
            year = year, season = season, episode = episode, quality = quality, part = part,
        )
    }

    /** Combina la información del nombre de fichero con la de su carpeta. */
    fun parse(file: MediaFile): ParsedName {
        var parsed = parse(file.fileName)
        val folder = parse(file.parentFolderName)
        if (parsed.season == null && parsed.episode != null) parsed = parsed.copy(season = folder.season ?: 1)
        if (parsed.year == null) parsed = parsed.copy(year = folder.year)
        if (parsed.quality == null) parsed = parsed.copy(quality = folder.quality)
        // Nombres genéricos ("01.mkv", "episode 3.mkv") → usar el título de la carpeta.
        val generic = parsed.title.length < 2 || parsed.title.all { it.isDigit() } ||
            parsed.title.lowercase().startsWith("episod")
        if (generic && folder.title.isNotEmpty() && file.parentFolderName != "/") {
            parsed = parsed.copy(title = folder.title, season = parsed.season ?: folder.season)
        }
        return parsed
    }

    fun isSample(name: String): Boolean {
        val lower = name.lowercase()
        return "sample" in lower || lower.startsWith("trailer") || "-trailer" in lower
    }

    fun cleanTitle(s: String): String {
        var t = s.replace(Regex("[._]"), " ")
        t = t.replace(Regex("""[\[({][^\])}]*$"""), "")
        t = t.replace(Regex("""[\[\](){}]"""), " ")
        t = t.replace(Regex("""\s+-\s*$"""), "")
        t = t.replace(Regex("""\s+"""), " ")
        return t.trim(' ', '-')
    }

    /** Normalización para agrupar/cachear: minúsculas, sin acentos ni signos. */
    fun normalizedKey(title: String): String {
        val folded = Normalizer.normalize(title, Normalizer.Form.NFD)
            .replace(Regex("\\p{M}+"), "")
            .lowercase()
        return folded.replace("&", "and")
            .replace(Regex("[^a-z0-9]+"), " ")
            .trim()
    }
}

object VideoExtensions {
    val all = setOf("mkv", "mp4", "m4v", "avi", "mov", "wmv", "ts", "m2ts", "webm", "flv", "mpg", "mpeg", "iso")
    fun isVideo(name: String): Boolean = name.substringAfterLast('.', "").lowercase() in all
}

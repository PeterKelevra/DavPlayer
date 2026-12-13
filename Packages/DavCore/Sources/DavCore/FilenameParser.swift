import Foundation

/// Resultado de interpretar un nombre de fichero/carpeta de release.
public struct ParsedName: Equatable, Sendable {
    public var title: String
    public var year: Int?
    public var season: Int?
    public var episode: Int?
    public var quality: String?
    /// Parte de una película dividida en varios ficheros (CD1, comunidad2…).
    public var part: Int? = nil

    public var isEpisode: Bool { episode != nil }
}

/// Extrae título, año, temporada/episodio y calidad de nombres tipo
/// "The.Matrix.1999.1080p.BluRay.x264-GRP.mkv" o "Game.of.Thrones.S01E02.720p.mkv".
public enum FilenameParser {
    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    // S01E02, S01.E02, S01 E02, S1E2 (también multi-episodio S01E01E02 → toma el primero)
    private static let seRegex = regex(#"\bS(\d{1,2})[ ._-]?E(\d{1,3})"#)
    // 1x02
    private static let xRegex = regex(#"\b(\d{1,2})x(\d{2,3})\b"#)
    // "Season 1 Episode 2", "Temporada 1 Capitulo 2"
    private static let longRegex = regex(#"\b(?:season|temporada)[ ._-]*(\d{1,2})[ ._-]*(?:episode|episodio|cap[ií]tulo|cap)[ ._-]*(\d{1,3})"#)
    // Cap.102 (formato habitual en releases españolas: 1 → temporada, 02 → episodio)
    private static let capRegex = regex(#"\bcap[ ._-]?(\d)(\d{2})\b"#)
    // Solo temporada: S01, Season 1, Temporada 1
    private static let seasonOnlyRegex = regex(#"\b(?:S(\d{1,2})|(?:season|temporada)[ ._-]*(\d{1,2}))\b"#)
    private static let yearRegex = regex(#"(?:^|[ ._(\[-])((?:19|20)\d{2})(?:$|[ ._)\]-])"#)
    // 1080p, 720p, BD1080, M1080, "1080 px", 4K, UHD
    private static let qualityRegex = regex(#"\b(?:bd|m|hd)?(2160|1080|720|576|480)(?:p|i| ?px)?\b|\b(4k|uhd)\b"#)
    // Dominios de webs de descargas: www.sitio.com, sitio2020.com, [www.sitio.net]
    private static let domainRegex = regex(#"[\[(]?\b(?:www\.)?[a-z0-9-]+\.(?:com|net|org|info)\b[\])]?"#)
    // Número de parte pegado a la palabra antes de la calidad: "comunidad1M1080" → "comunidad cd1 M1080"
    private static let gluedPartRegex = regex(#"([a-z])(\d{1,2})((?:m|bd|hd)?(?:2160|1080|720|480)p?)\b"#)
    // Marcadores explícitos de parte. No se usa "Part N" porque forma parte de títulos reales.
    private static let partRegex = regex(#"\b(?:cd|disco?)[ ._-]?(\d{1,2})\b"#)

    /// Palabras a partir de las cuales el resto del nombre es "basura" técnica.
    private static let junkRegex = regex(#"\b(2160p|1080p|1080i|720p|576p|480p|4k|uhd|hdr10?|dv|dovi|bluray|blu-ray|bdrip|brrip|bdremux|remux|bd(?:2160|1080|720)|m(?:2160|1080|720)|microhd|\d{3,4} ?px|v\.? ?extendida|versi[oó]n extendida|web-?dl|webrip|web|hdtv|dvdrip|dvd|hdrip|x264|x265|h\.?264|h\.?265|hevc|avc|xvid|aac|ac3|eac3|dts|truehd|atmos|ddp?5\.1|10bit|proper|repack|extended|unrated|remastered|imax|multi|dual|castellano|spanish|latino|esp|subs?|vose|complete|completa)\b"#)

    public static func parse(_ rawName: String) -> ParsedName {
        var name = rawName
        if VideoExtensions.isVideo(name) { name = (name as NSString).deletingPathExtension }
        // Quita etiquetas tipo [www.sitio.com] o [GRUPO] al inicio.
        name = name.replacingOccurrences(of: #"^\s*\[[^\]]*\]\s*"#, with: "", options: .regularExpression)
        name = replace(domainRegex, in: name, with: " ")
        name = replace(gluedPartRegex, in: name, with: "$1 cd$2 $3")
        let ns = name as NSString
        let full = NSRange(location: 0, length: ns.length)

        var season: Int?
        var episode: Int?
        var cut = ns.length

        func apply(_ m: NSTextCheckingResult?, seasonGroup: Int = 1, episodeGroup: Int = 2) -> Bool {
            guard let m else { return false }
            season = Int(ns.substring(with: m.range(at: seasonGroup)))
            episode = Int(ns.substring(with: m.range(at: episodeGroup)))
            cut = min(cut, m.range.location)
            return true
        }

        if !apply(seRegex.firstMatch(in: name, range: full)),
           !apply(longRegex.firstMatch(in: name, range: full)),
           !apply(xRegex.firstMatch(in: name, range: full)) {
            _ = apply(capRegex.firstMatch(in: name, range: full))
        }
        if let m = seasonOnlyRegex.firstMatch(in: name, range: full), m.range.location > 0 {
            if episode == nil {
                let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                season = Int(ns.substring(with: r))
            }
            cut = min(cut, m.range.location)
        }

        // Año: el último año plausible antes del corte (evita "2001: A Space Odyssey" como año).
        var year: Int?
        let years = yearRegex.matches(in: name, range: full).filter { $0.range(at: 1).location > 0 }
        if let y = years.last(where: { $0.range(at: 1).location < cut }) ?? (episode == nil ? years.last : nil) {
            year = Int(ns.substring(with: y.range(at: 1)))
            cut = min(cut, y.range.location)
        }

        if let j = junkRegex.firstMatch(in: name, range: full), j.range.location > 0 {
            cut = min(cut, j.range.location)
        }

        var part: Int?
        if episode == nil, let m = partRegex.firstMatch(in: name, range: full), m.range.location > 0 {
            part = Int(ns.substring(with: m.range(at: 1)))
            cut = min(cut, m.range.location)
        }

        var quality: String?
        if let q = qualityRegex.firstMatch(in: name, range: full) {
            let r = q.range(at: 1).location != NSNotFound ? q.range(at: 1) : q.range(at: 2)
            let value = ns.substring(with: r).lowercased()
            quality = (value == "4k" || value == "uhd") ? "2160p" : value + "p"
        }

        let title = cleanTitle(ns.substring(to: cut))
        return ParsedName(title: title.isEmpty ? cleanTitle(name) : title,
                          year: year, season: season, episode: episode, quality: quality, part: part)
    }

    private static func replace(_ re: NSRegularExpression, in s: String, with template: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }

    /// Combina la información del nombre de fichero con la de su carpeta (útil en packs de temporada
    /// o películas con ficheros mal nombrados).
    public static func parse(file: MediaFile) -> ParsedName {
        var parsed = parse(file.fileName)
        let folder = parse(file.parentFolderName)
        if parsed.season == nil, parsed.episode != nil { parsed.season = folder.season ?? 1 }
        if parsed.year == nil { parsed.year = folder.year }
        if parsed.quality == nil { parsed.quality = folder.quality }
        // Nombres de fichero genéricos ("01.mkv", "episode 3.mkv") → usar el título de la carpeta.
        let genericTitle = parsed.title.count < 2 || parsed.title.allSatisfy(\.isNumber)
            || parsed.title.lowercased().hasPrefix("episod")
        if genericTitle, !folder.title.isEmpty, file.parentFolderName != "/" {
            parsed.title = folder.title
            if parsed.season == nil { parsed.season = folder.season }
        }
        return parsed
    }

    public static func isSample(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("sample") || lower.hasPrefix("trailer") || lower.contains("-trailer")
    }

    static func cleanTitle(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"[._]"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[\[\(\{][^\]\)\}]*$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[\[\]\(\)\{\}]"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+-\s*$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " -"))
    }

    /// Normalización para agrupar/cachear: minúsculas, sin acentos ni signos.
    public static func normalizedKey(_ title: String) -> String {
        title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: "&", with: "and")
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

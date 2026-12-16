import Foundation

/// Agrupa los ficheros escaneados en películas y series y les asigna metadatos.
public struct LibraryBuilder: Sendable {
    public struct Group: Sendable {
        public var key: String
        public var kind: MediaKind
        public var title: String
        public var year: Int?
        public var files: [LibraryFile]
        /// Claves automáticas (sin mapeo) de los ficheros del grupo.
        public var naturalKeys: Set<String> = []
        public var override: MatchOverride?
    }

    /// Quita los ficheros repetidos: el mismo vídeo puede aparecer en varias carpetas del servidor
    /// (en Real-Debrid, en /torrents y en /links si se ha reproducido). Mismo servidor, nombre y tamaño
    /// = mismo fichero; dos servidores con la misma URL y usuario cuentan como el mismo (`serverKey`).
    /// Se conserva la copia descargada (`preferred`), después la que no está en /links
    /// y, si no, la de ruta más corta.
    public static func dedupe(_ files: [MediaFile], serverKey: (UUID) -> String = { $0.uuidString },
                              preferred: (MediaFile) -> Bool = { _ in false }) -> [MediaFile] {
        func rank(_ f: MediaFile) -> (Int, Int, Int) {
            (preferred(f) ? 0 : 1, f.path.lowercased().hasPrefix("/links/") ? 1 : 0, f.path.count)
        }
        var best: [String: MediaFile] = [:]
        for f in files {
            guard let size = f.size else { continue }
            let key = "\(serverKey(f.serverID))|\(f.fileName.lowercased())|\(size)"
            if let prev = best[key], rank(prev) <= rank(f) { continue }
            best[key] = f
        }
        let keep = Set(best.values.map(\.id))
        return files.filter { $0.size == nil || keep.contains($0.id) }
    }

    static func naturalKey(kind: MediaKind, title: String, year: Int?) -> String {
        // Las películas se agrupan también por año (remakes con mismo título).
        "\(kind.rawValue)|\(FilenameParser.normalizedKey(title))" + (kind == .movie ? "|\(year ?? 0)" : "")
    }

    public init() {}

    /// Paso 1 (sin red): agrupar ficheros por título normalizado + tipo, aplicando los mapeos manuales
    /// (`overrides`, con claves `MatchOverride.fileKey` / `MatchOverride.groupKey`).
    public func group(_ files: [MediaFile], overrides: [String: MatchOverride] = [:]) -> [Group] {
        var groups: [String: Group] = [:]
        for file in files {
            let p = FilenameParser.parse(file: file)
            let naturalKind: MediaKind = p.isEpisode ? .series : .movie
            let natural = Self.naturalKey(kind: naturalKind, title: p.title, year: p.year)
            let override = overrides[MatchOverride.fileKey(file.id)] ?? overrides[MatchOverride.groupKey(natural)]

            let kind = override?.kind ?? naturalKind
            let title = override?.title ?? p.title
            let year = override != nil ? override?.year : p.year
            let key = override.map { "override|" + ($0.imdbID ?? Self.naturalKey(kind: $0.kind, title: $0.title, year: $0.year)) }
                ?? natural
            let lf = LibraryFile(file: file, season: p.season, episode: p.episode, quality: p.quality)
            if groups[key] == nil {
                groups[key] = Group(key: key, kind: kind, title: title, year: year, files: [lf],
                                    naturalKeys: [natural], override: override)
            } else {
                groups[key]!.files.append(lf)
                groups[key]!.naturalKeys.insert(natural)
                if groups[key]!.year == nil, override == nil { groups[key]!.year = p.year }
            }
        }
        return Array(groups.values)
    }

    /// Paso 2: resolver metadatos en Cinemeta. Reutiliza los matches previos (`previous`) para no
    /// volver a consultar títulos ya conocidos. Fusiona grupos que resuelven al mismo imdbID.
    public func build(files: [MediaFile], previous: [LibraryItem], cinemeta: CinemetaClient,
                      overrides: [String: MatchOverride] = [:],
                      maxConcurrent: Int = 6,
                      progress: (@Sendable (Int, Int) -> Void)? = nil) async -> [LibraryItem] {
        let groups = group(files, overrides: overrides)
        // Metadatos ya conocidos de la biblioteca anterior, por clave de grupo y por imdbID.
        var known: [String: TitleMeta] = [:]
        var byID: [String: TitleMeta] = [:]
        var addedAt: [String: Date] = [:]
        for item in previous {
            addedAt[item.id] = item.addedAt
            guard let meta = item.meta else { continue }
            byID[meta.imdbID] = meta
            // Solo cacheamos por clave las identificaciones automáticas: un mapeo cambiado debe re-resolverse.
            if item.override == nil {
                for key in item.matchKeys ?? [Self.naturalKey(kind: item.kind, title: item.parsedTitle, year: item.parsedYear)] {
                    known[key] = meta
                }
            } else if let o = item.override, o.imdbID == nil {
                known["override|" + Self.naturalKey(kind: o.kind, title: o.title, year: o.year)] = meta
            }
        }
        let knownSnapshot = known
        let byIDSnapshot = byID

        let total = groups.count
        let resolved: [(Group, TitleMeta?)] = await withTaskGroup(of: (Group, TitleMeta?).self) { tg in
            var out: [(Group, TitleMeta?)] = []
            var iterator = groups.makeIterator()
            var running = 0
            func addNext() -> Bool {
                guard let g = iterator.next() else { return false }
                tg.addTask {
                    if let id = g.override?.imdbID {
                        if let m = byIDSnapshot[id], m.kind == g.kind { return (g, m) }
                        return (g, try? await cinemeta.meta(imdbID: id, kind: g.kind))
                    }
                    if let m = knownSnapshot[g.key] { return (g, m) }
                    let m = try? await cinemeta.match(title: g.title, year: g.year, kind: g.kind)
                    return (g, m)
                }
                return true
            }
            while running < maxConcurrent, addNext() { running += 1 }
            for await r in tg {
                out.append(r)
                progress?(out.count, total)
                _ = addNext()
            }
            return out
        }

        var items: [String: LibraryItem] = [:]
        let now = Date()
        for (g, meta) in resolved {
            let id = meta?.imdbID ?? "local:\(g.key)"
            if var existing = items[id] {
                existing.files.append(contentsOf: g.files)
                existing.matchKeys = Array(Set(existing.matchKeys ?? []).union(g.naturalKeys)).sorted()
                if existing.override == nil { existing.override = g.override }
                items[id] = existing
            } else {
                var item = LibraryItem(id: id, kind: g.kind, meta: meta, parsedTitle: g.title, parsedYear: g.year,
                                       files: g.files, addedAt: addedAt[id] ?? now)
                item.matchKeys = g.naturalKeys.sorted()
                item.override = g.override
                items[id] = item
            }
        }
        return items.values.map { item in
            var item = item
            item.files.sort { ($0.season ?? 0, $0.episode ?? 0, $0.file.path) < ($1.season ?? 0, $1.episode ?? 0, $1.file.path) }
            return item
        }.sorted { $0.addedAt != $1.addedAt ? $0.addedAt > $1.addedAt : $0.displayName < $1.displayName }
    }
}

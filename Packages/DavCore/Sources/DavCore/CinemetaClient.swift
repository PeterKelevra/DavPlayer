import Foundation

/// Cliente de Cinemeta (addon de metadatos público de Stremio, basado en IMDb).
/// No requiere API key. Los textos vienen en inglés.
public actor CinemetaClient {
    public static let defaultBase = URL(string: "https://v3-cinemeta.strem.io")!

    private let base: URL
    private let session: URLSession
    private var metaCache: [String: TitleMeta] = [:]

    public init(base: URL = CinemetaClient.defaultBase, session: URLSession = .shared) {
        self.base = base
        self.session = session
    }

    public struct SearchResult: Decodable, Sendable {
        public let id: String
        public let name: String
        public let releaseInfo: String?
        public let poster: String?
        public let type: String?

        public init(id: String, name: String, releaseInfo: String?, poster: String?, type: String?) {
            self.id = id
            self.name = name
            self.releaseInfo = releaseInfo
            self.poster = poster
            self.type = type
        }
    }

    public func search(_ query: String, kind: MediaKind) async throws -> [SearchResult] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?&="))) ?? query
        let url = URL(string: "\(base.absoluteString)/catalog/\(kind.rawValue)/top/search=\(encoded).json")!
        struct Response: Decodable { let metas: [SearchResult]? }
        let (data, _) = try await session.data(from: url)
        return (try? JSONDecoder().decode(Response.self, from: data))?.metas ?? []
    }

    public func meta(imdbID: String, kind: MediaKind) async throws -> TitleMeta {
        if let cached = metaCache[imdbID] { return cached }
        let url = base.appendingPathComponent("meta/\(kind.rawValue)/\(imdbID).json")
        let (data, _) = try await session.data(from: url)
        let decoded = try JSONDecoder().decode(MetaResponse.self, from: data)
        let meta = decoded.meta.toTitleMeta(kind: kind, fallbackID: imdbID)
        metaCache[imdbID] = meta
        return meta
    }

    /// Busca el mejor candidato para un título/año y devuelve sus metadatos completos.
    public func match(title: String, year: Int?, kind: MediaKind) async throws -> TitleMeta? {
        var results = try await search(title, kind: kind)
        if results.isEmpty, kind == .movie, let year {
            results = try await search("\(title) \(year)", kind: kind)
        }
        guard let best = Self.pickBest(results, title: title, year: year) else { return nil }
        return try await meta(imdbID: best.id, kind: kind)
    }

    static func pickBest(_ results: [SearchResult], title: String, year: Int?) -> SearchResult? {
        let key = FilenameParser.normalizedKey(title)
        func score(_ r: SearchResult, index: Int) -> Int {
            var s = 100 - index * 5 // Cinemeta ya ordena por relevancia/popularidad
            let rKey = FilenameParser.normalizedKey(r.name)
            if rKey == key { s += 100 } else if rKey.hasPrefix(key) || key.hasPrefix(rKey) { s += 30 }
            if let year, let start = r.releaseInfo.flatMap({ Int($0.prefix(4)) }) {
                let diff = abs(start - year)
                s += diff == 0 ? 80 : (diff == 1 ? 40 : -diff * 10)
            }
            return s
        }
        return results.enumerated().max { score($0.element, index: $0.offset) < score($1.element, index: $1.offset) }?.element
    }
}

private struct MetaResponse: Decodable {
    let meta: RawMeta
}

private struct RawMeta: Decodable {
    let id: String?
    let imdb_id: String?
    let name: String
    let year: String?
    let releaseInfo: String?
    let poster: String?
    let background: String?
    let logo: String?
    let description: String?
    let genres: [String]?
    let genre: [String]?
    let imdbRating: String?
    let runtime: String?
    let cast: [String]?
    let videos: [RawVideo]?

    struct RawVideo: Decodable {
        let season: Int?
        let episode: Int?
        let number: Int?
        let name: String?
        let title: String?
        let overview: String?
        let description: String?
        let thumbnail: String?
        let released: String?
    }

    func toTitleMeta(kind: MediaKind, fallbackID: String) -> TitleMeta {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let episodes: [EpisodeMeta] = (videos ?? []).compactMap { v in
            guard let s = v.season, let e = v.episode ?? v.number else { return nil }
            return EpisodeMeta(season: s, episode: e, name: v.name ?? v.title,
                               overview: v.overview ?? v.description,
                               thumbnail: v.thumbnail.flatMap(URL.init(string:)),
                               released: v.released.flatMap { iso.date(from: $0) })
        }.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }

        return TitleMeta(
            imdbID: imdb_id ?? id ?? fallbackID,
            kind: kind,
            name: name,
            year: releaseInfo ?? year,
            // Póster en tamaño medio en vez del "small" por defecto.
            poster: (poster?.replacingOccurrences(of: "/poster/small/", with: "/poster/medium/")).flatMap(URL.init(string:)),
            background: background.flatMap(URL.init(string:)),
            logo: logo.flatMap(URL.init(string:)),
            description: description,
            genres: genres ?? genre ?? [],
            imdbRating: imdbRating,
            runtime: runtime,
            cast: cast ?? [],
            episodes: episodes
        )
    }
}

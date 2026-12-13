import Foundation

/// Subtítulo disponible online.
public struct SubtitleResult: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var url: URL
    /// Código ISO 639-2 tal como lo da OpenSubtitles ("spa", "eng"…).
    public var lang: String
    public var fileName: String?
    public var release: String?

    public var language: SubtitleLanguage? { SubtitleLanguage(code: lang) }
    public var displayName: String { release ?? fileName ?? "Subtítulo \(id)" }
}

/// Idiomas que se buscan (por decisión de producto: solo español e inglés).
public enum SubtitleLanguage: String, CaseIterable, Codable, Sendable {
    case spanish
    case latinSpanish
    case english

    public init?(code: String) {
        switch code.lowercased() {
        case "spa", "es": self = .spanish
        case "spl", "spn", "ea", "es-419": self = .latinSpanish
        case "eng", "en": self = .english
        default: return nil
        }
    }

    public var displayName: String {
        switch self {
        case .spanish: return "Español"
        case .latinSpanish: return "Español (Latinoamérica)"
        case .english: return "Inglés"
        }
    }
}

/// Busca subtítulos en el addon público de OpenSubtitles para Stremio (sin API key).
/// Usa el id de IMDb, igual que Cinemeta.
public struct SubtitleClient: Sendable {
    public static let defaultBase = URL(string: "https://opensubtitles-v3.strem.io")!
    private let base: URL
    private let session: URLSession

    public init(base: URL = SubtitleClient.defaultBase, session: URLSession = .shared) {
        self.base = base
        self.session = session
    }

    public func search(imdbID: String, season: Int? = nil, episode: Int? = nil) async throws -> [SubtitleResult] {
        let path: String
        if let season, let episode {
            path = "subtitles/series/\(imdbID):\(season):\(episode).json"
        } else {
            path = "subtitles/movie/\(imdbID).json"
        }
        let (data, _) = try await session.data(from: base.appendingPathComponent(path))
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> [SubtitleResult] {
        struct Response: Decodable { let subtitles: [Raw]? }
        struct Raw: Decodable {
            let id: String?
            let url: String
            let lang: String
            let subtitleFileName: String?
            let movieReleaseName: String?
        }
        let raw = try JSONDecoder().decode(Response.self, from: data).subtitles ?? []
        var seen = Set<String>()
        return raw.compactMap { r -> SubtitleResult? in
            guard SubtitleLanguage(code: r.lang) != nil, let url = URL(string: r.url) else { return nil }
            let id = r.id ?? r.url
            guard seen.insert(id).inserted else { return nil }
            return SubtitleResult(id: id, url: url, lang: r.lang, fileName: r.subtitleFileName, release: r.movieReleaseName)
        }
        .sorted { ($0.language?.sortOrder ?? 9) < ($1.language?.sortOrder ?? 9) }
    }
}

extension SubtitleLanguage {
    var sortOrder: Int {
        switch self {
        case .spanish: return 0
        case .latinSpanish: return 1
        case .english: return 2
        }
    }
}

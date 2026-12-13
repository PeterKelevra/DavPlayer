import Foundation

/// Configuración de un servidor WebDAV (p. ej. Real-Debrid, Zurg, rclone, NAS…).
public struct ServerConfig: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// URL base, p. ej. https://dav.real-debrid.com
    public var baseURL: URL
    public var username: String
    /// Carpetas a escanear, relativas a la base (p. ej. "/torrents", "/links").
    public var rootPaths: [String]

    public init(id: UUID = UUID(), name: String, baseURL: URL, username: String, rootPaths: [String] = ["/"]) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.username = username
        self.rootPaths = rootPaths
    }
}

/// Un elemento devuelto por PROPFIND.
public struct DAVItem: Hashable, Sendable {
    /// Ruta absoluta en el servidor, decodificada (p. ej. "/torrents/Movie (2020)/movie.mkv").
    public var path: String
    public var isDirectory: Bool
    public var size: Int64?
    public var modified: Date?
    public var contentType: String?

    public var name: String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }
}

/// Un fichero de vídeo descubierto en el WebDAV.
public struct MediaFile: Codable, Hashable, Identifiable, Sendable {
    public var serverID: UUID
    public var path: String
    public var size: Int64?
    public var modified: Date?
    public var id: String { "\(serverID.uuidString)|\(path)" }

    public init(serverID: UUID, path: String, size: Int64? = nil, modified: Date? = nil) {
        self.serverID = serverID
        self.path = path
        self.size = size
        self.modified = modified
    }

    public var fileName: String { (path as NSString).lastPathComponent }
    public var parentFolderName: String {
        ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
    }
    public var fileExtension: String { (path as NSString).pathExtension.lowercased() }
}

public enum MediaKind: String, Codable, Sendable {
    case movie
    case series
}

/// Metadatos de un título (película o serie) obtenidos de Cinemeta.
public struct TitleMeta: Codable, Hashable, Sendable {
    public var imdbID: String
    public var kind: MediaKind
    public var name: String
    public var year: String?
    public var poster: URL?
    public var background: URL?
    public var logo: URL?
    public var description: String?
    public var genres: [String]
    public var imdbRating: String?
    public var runtime: String?
    public var cast: [String]
    public var episodes: [EpisodeMeta]

    public init(imdbID: String, kind: MediaKind, name: String, year: String? = nil, poster: URL? = nil,
                background: URL? = nil, logo: URL? = nil, description: String? = nil, genres: [String] = [],
                imdbRating: String? = nil, runtime: String? = nil, cast: [String] = [], episodes: [EpisodeMeta] = []) {
        self.imdbID = imdbID
        self.kind = kind
        self.name = name
        self.year = year
        self.poster = poster
        self.background = background
        self.logo = logo
        self.description = description
        self.genres = genres
        self.imdbRating = imdbRating
        self.runtime = runtime
        self.cast = cast
        self.episodes = episodes
    }
}

public struct EpisodeMeta: Codable, Hashable, Sendable {
    public var season: Int
    public var episode: Int
    public var name: String?
    public var overview: String?
    public var thumbnail: URL?
    public var released: Date?
}

/// Entrada del catálogo: un título con los ficheros que le corresponden.
public struct LibraryItem: Codable, Hashable, Identifiable, Sendable {
    /// imdbID si hay match; si no, "local:<titulo normalizado>".
    public var id: String
    public var kind: MediaKind
    public var meta: TitleMeta?
    /// Título deducido del nombre de fichero (para elementos sin match).
    public var parsedTitle: String
    public var parsedYear: Int?
    public var files: [LibraryFile]
    public var addedAt: Date
    /// Claves de agrupación automática de sus ficheros (para asociar mapeos manuales).
    public var matchKeys: [String]?
    /// Identificación manual activa, si la hay.
    public var override: MatchOverride?

    public var displayName: String { meta?.name ?? parsedTitle }
    public var displayYear: String? { meta?.year ?? parsedYear.map(String.init) }

    public init(id: String, kind: MediaKind, meta: TitleMeta?, parsedTitle: String, parsedYear: Int?,
                files: [LibraryFile], addedAt: Date) {
        self.id = id
        self.kind = kind
        self.meta = meta
        self.parsedTitle = parsedTitle
        self.parsedYear = parsedYear
        self.files = files
        self.addedAt = addedAt
    }
}

/// Identificación manual: con qué nombre/año/tipo buscar los metadatos y, opcionalmente,
/// qué resultado concreto usar. Se guarda asociada a los ficheros y se respeta en cada escaneo.
public struct MatchOverride: Codable, Hashable, Sendable {
    public var title: String
    public var year: Int?
    public var kind: MediaKind
    /// Resultado elegido a mano; nil = usar la mejor coincidencia automática para `title`.
    public var imdbID: String?
    public var updatedAt: Date

    public init(title: String, year: Int?, kind: MediaKind, imdbID: String?, updatedAt: Date = Date()) {
        self.title = title
        self.year = year
        self.kind = kind
        self.imdbID = imdbID
        self.updatedAt = updatedAt
    }

    public static func fileKey(_ fileID: String) -> String { "file:\(fileID)" }
    public static func groupKey(_ key: String) -> String { "group:\(key)" }
}

public struct LibraryFile: Codable, Hashable, Identifiable, Sendable {
    public var file: MediaFile
    public var season: Int?
    public var episode: Int?
    public var quality: String?
    public var id: String { file.id }

    public init(file: MediaFile, season: Int? = nil, episode: Int? = nil, quality: String? = nil) {
        self.file = file
        self.season = season
        self.episode = episode
        self.quality = quality
    }
}

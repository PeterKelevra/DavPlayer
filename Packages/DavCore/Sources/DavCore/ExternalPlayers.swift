import Foundation

/// Reproductores externos de iOS a los que se puede enviar un stream mediante URL scheme.
/// Por decisión de producto solo se ofrece VLC.
public enum ExternalPlayer: String, CaseIterable, Identifiable, Sendable {
    case vlc

    public var id: String { rawValue }

    public var displayName: String { "VLC" }

    /// Esquema a declarar en LSApplicationQueriesSchemes para poder comprobar si está instalada.
    public var scheme: String { "vlc-x-callback" }

    public func launchURL(for stream: URL) -> URL? {
        let encoded = stream.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? stream.absoluteString
        return URL(string: "vlc-x-callback://x-callback-url/stream?url=\(encoded)")
    }
}

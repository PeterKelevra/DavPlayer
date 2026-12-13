import Foundation
import Observation
import DavCore

/// Subtítulos descargados, guardados junto a cada fichero de vídeo (sirven también sin conexión).
@MainActor
@Observable
final class SubtitleStore {
    static let shared = SubtitleStore()

    struct Saved: Codable, Hashable, Identifiable {
        var id: String               // id del subtítulo en OpenSubtitles
        var lang: String
        var name: String
        var fileName: String         // relativo a la carpeta de subtítulos
        var language: SubtitleLanguage? { SubtitleLanguage(code: lang) }
    }

    /// fileID del vídeo → subtítulos descargados.
    private(set) var saved: [String: [Saved]] = [:]
    /// fileID del vídeo → último subtítulo elegido (se activa solo al reproducir).
    private(set) var selected: [String: String] = [:]
    /// fileID del vídeo → desfase de subtítulos en segundos (+ = aparecen más tarde).
    private(set) var delays: [String: Double] = [:]

    private let client = SubtitleClient()

    private struct State: Codable {
        var saved: [String: [Saved]]
        var selected: [String: String]
        var delays: [String: Double]?
    }

    static let directory: URL = {
        let dir = Persistence.directory.appendingPathComponent("Subtitulos", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init() {
        let state = Persistence.load(State.self, from: "subtitles.json")
        saved = state?.saved ?? [:]
        selected = state?.selected ?? [:]
        delays = state?.delays ?? [:]
    }

    func delay(for fileID: String) -> Double { delays[fileID] ?? 0 }

    func setDelay(_ seconds: Double, for fileID: String) {
        delays[fileID] = seconds == 0 ? nil : seconds
        persist()
    }

    func search(for request: PlaybackRequest) async throws -> [SubtitleResult] {
        guard let imdbID = request.item.meta?.imdbID else { return [] }
        if request.file.episode != nil {
            return try await client.search(imdbID: imdbID, season: request.file.season ?? 1, episode: request.file.episode)
        }
        return try await client.search(imdbID: imdbID)
    }

    func savedSubtitles(for fileID: String) -> [Saved] { saved[fileID] ?? [] }

    func localURL(_ sub: Saved) -> URL { Self.directory.appendingPathComponent(sub.fileName) }

    func selectedSubtitle(for fileID: String) -> Saved? {
        guard let id = selected[fileID] else { return nil }
        return saved[fileID]?.first { $0.id == id }
    }

    /// Descarga (o reutiliza) un subtítulo y lo marca como elegido para ese vídeo.
    func download(_ result: SubtitleResult, for fileID: String) async throws -> Saved {
        if let existing = saved[fileID]?.first(where: { $0.id == result.id }),
           FileManager.default.fileExists(atPath: localURL(existing).path) {
            select(existing.id, for: fileID)
            return existing
        }
        let (data, response) = try await URLSession.shared.data(from: result.url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let safeID = result.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let fileName = "\(abs(fileID.hashValue))-\(result.lang)-\(safeID).srt"
        try data.write(to: Self.directory.appendingPathComponent(fileName), options: .atomic)
        let sub = Saved(id: result.id, lang: result.lang, name: result.displayName, fileName: fileName)
        saved[fileID, default: []].append(sub)
        select(sub.id, for: fileID)
        return sub
    }

    func select(_ subtitleID: String?, for fileID: String) {
        selected[fileID] = subtitleID
        persist()
    }

    func delete(_ sub: Saved, for fileID: String) {
        try? FileManager.default.removeItem(at: localURL(sub))
        saved[fileID]?.removeAll { $0.id == sub.id }
        if selected[fileID] == sub.id { selected[fileID] = nil }
        persist()
    }

    private func persist() {
        Persistence.save(State(saved: saved, selected: selected, delays: delays), to: "subtitles.json")
    }
}

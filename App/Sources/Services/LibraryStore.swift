import Foundation
import Observation
import DavCore
import os

let libraryLog = Logger(subsystem: "DavPlayer", category: "library")

/// Estado global: servidores configurados, catálogo y progreso de reproducción.
@MainActor
@Observable
final class LibraryStore {
    static let shared = LibraryStore()

    private(set) var servers: [ServerConfig] = []
    private(set) var items: [LibraryItem] = []
    private(set) var lastScan: Date?
    /// Segundos reproducidos por id de fichero (para "continuar viendo").
    private(set) var progress: [String: PlaybackProgress] = [:]

    /// Reproducción activa (se presenta a pantalla completa desde RootView).
    var nowPlaying: PlaybackRequest?

    var isScanning = false
    var scanStatus = ""
    var lastError: String?

    private let cinemeta = CinemetaClient()
    /// Mapeos manuales de identificación (claves MatchOverride.fileKey / groupKey).
    private(set) var overrides: [String: MatchOverride] = [:]

    struct PlaybackProgress: Codable, Hashable {
        var position: Double   // segundos
        var duration: Double   // segundos
        var updatedAt: Date
        var fraction: Double { duration > 0 ? min(1, position / duration) : 0 }
        var isWatched: Bool { fraction > 0.92 }
    }

    private struct LibraryCache: Codable {
        var items: [LibraryItem]
        var lastScan: Date?
    }

    init() {
        servers = Persistence.load([ServerConfig].self, from: "servers.json") ?? []
        let cache = Persistence.load(LibraryCache.self, from: "library.json")
        items = cache?.items ?? []
        lastScan = cache?.lastScan
        progress = Persistence.load([String: PlaybackProgress].self, from: "progress.json") ?? [:]
        overrides = Persistence.load([String: MatchOverride].self, from: "overrides.json") ?? [:]
        #if DEBUG
        // Prueba: simula que el Llavero ha perdido las contraseñas (como tras un cambio de firma).
        if ProcessInfo.processInfo.arguments.contains("-debugDropKeychain") {
            servers.forEach { Keychain.delete($0.id.uuidString) }
        }
        #endif
        Credentials.ensureBackup(for: servers.map(\.id.uuidString))
    }

    // MARK: - Consultas

    var movies: [LibraryItem] { items.filter { $0.kind == .movie } }
    var series: [LibraryItem] { items.filter { $0.kind == .series } }

    var continueWatching: [(item: LibraryItem, file: LibraryFile)] {
        let byFile = Dictionary(items.flatMap { item in item.files.map { ($0.id, (item, $0)) } },
                                uniquingKeysWith: { a, _ in a })
        return progress
            .filter { !$0.value.isWatched && $0.value.position > 60 }
            .sorted { $0.value.updatedAt > $1.value.updatedAt }
            .compactMap { byFile[$0.key] }
            .prefix(20)
            .map { (item: $0.0, file: $0.1) }
    }

    /// true si no hay contraseña guardada para el servidor (p. ej. el Llavero no es accesible
    /// tras reinstalar la app con otra firma).
    func isPasswordMissing(_ serverID: UUID) -> Bool {
        (Credentials.get(serverID.uuidString) ?? "").isEmpty
    }

    func client(for serverID: UUID) -> WebDAVClient? {
        guard let server = servers.first(where: { $0.id == serverID }) else { return nil }
        return WebDAVClient(config: server, password: Credentials.get(server.id.uuidString) ?? "")
    }

    /// URL remota del fichero con credenciales embebidas (para VLCKit y reproductores externos).
    func streamURL(for file: MediaFile) -> URL? {
        client(for: file.serverID)?.authenticatedURL(for: file.path)
    }

    // MARK: - Servidores

    /// Guarda el servidor. Devuelve false si la contraseña no se pudo guardar en el Llavero.
    @discardableResult
    func saveServer(_ server: ServerConfig, password: String?) -> Bool {
        var passwordSaved = true
        if let password {
            passwordSaved = Credentials.set(password, for: server.id.uuidString)
        }
        if let i = servers.firstIndex(where: { $0.id == server.id }) {
            servers[i] = server
        } else {
            servers.append(server)
        }
        Persistence.save(servers, to: "servers.json")
        return passwordSaved
    }

    func deleteServer(_ server: ServerConfig) {
        servers.removeAll { $0.id == server.id }
        Credentials.delete(server.id.uuidString)
        Persistence.save(servers, to: "servers.json")
        items = items.compactMap { item in
            var item = item
            item.files.removeAll { $0.file.serverID == server.id }
            return item.files.isEmpty ? nil : item
        }
        saveLibrary()
    }

    func testConnection(_ server: ServerConfig, password: String) async throws -> Int {
        let client = WebDAVClient(config: server, password: password)
        return try await client.list(server.rootPaths.first ?? "/").count
    }

    // MARK: - Escaneo

    func refreshIfStale() async {
        guard !servers.isEmpty else { return }
        if let lastScan, Date().timeIntervalSince(lastScan) < 60 * 60 { return }
        await scan()
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        lastError = nil
        defer { isScanning = false; scanStatus = "" }

        var files: [MediaFile] = []
        for server in servers {
            guard let client = client(for: server.id) else { continue }
            scanStatus = "Explorando \(server.name)…"
            let previous = items.flatMap(\.files).map(\.file).filter { $0.serverID == server.id }
            do {
                let result = try await client.scanVideos(roots: server.rootPaths) { folders in
                    Task { @MainActor in LibraryStore.shared.scanStatus = "Explorando \(server.name)… \(folders) carpetas" }
                }
                files.append(contentsOf: result.files)
                if !result.failedFolders.isEmpty {
                    // De las carpetas que no se pudieron leer se conserva lo que ya se conocía
                    let prefixes = result.failedFolders.map { WebDAVClient.normalize($0) + "/" }
                    let found = Set(result.files.map(\.id))
                    files.append(contentsOf: previous.filter { f in
                        !found.contains(f.id) && prefixes.contains { WebDAVClient.normalize(f.path).hasPrefix($0) }
                    })
                    let n = result.failedFolders.count
                    libraryLog.error("escaneo \(server.name, privacy: .public): \(n) carpetas sin leer: \(result.firstError ?? "-", privacy: .public)")
                    lastError = "\(server.name): no se \(n == 1 ? "pudo" : "pudieron") leer \(n) \(n == 1 ? "carpeta" : "carpetas") (\(result.firstError ?? "error")). Vuelve a escanear más tarde."
                }
            } catch {
                libraryLog.error("escaneo \(server.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                lastError = "\(server.name): \(error.localizedDescription)"
                // Si falla el servidor entero, conservamos sus ficheros anteriores.
                files.append(contentsOf: previous)
            }
        }

        // Los ficheros descargados siguen en el catálogo aunque desaparezcan del WebDAV.
        let known = Set(files.map(\.id))
        let downloadedOrphans = items.flatMap(\.files).map(\.file)
            .filter { !known.contains($0.id) && DownloadManager.shared.isDownloaded($0) }
        files.append(contentsOf: downloadedOrphans)

        scanStatus = "Buscando información…"
        // El mismo servidor añadido dos veces (misma URL y usuario) cuenta como uno.
        let serverKeys = Dictionary(servers.map { ($0.id, $0.baseURL.absoluteString.lowercased() + "|" + $0.username) },
                                    uniquingKeysWith: { a, _ in a })
        let unique = LibraryBuilder.dedupe(files, serverKey: { serverKeys[$0] ?? $0.uuidString }) {
            DownloadManager.shared.isDownloaded($0)
        }
        let built = await LibraryBuilder().build(files: unique, previous: items, cinemeta: cinemeta,
                                                 overrides: overrides) { done, total in
            Task { @MainActor in LibraryStore.shared.scanStatus = "Buscando información… \(done)/\(total)" }
        }
        items = built
        lastScan = Date()
        saveLibrary()
    }

    // MARK: - Identificación manual

    /// Asocia un mapeo manual a `files` (por defecto, todos los del elemento). Si se aplica a todos,
    /// también se asocia a su nombre detectado para que los ficheros nuevos con ese nombre lo hereden;
    /// si es solo a algunos (p. ej. un torrent con varias películas), queda solo en esos ficheros.
    /// Devuelve el id del elemento en el que acaban esos ficheros.
    @discardableResult
    func setOverride(for item: LibraryItem, files: [LibraryFile]? = nil,
                     title: String, year: Int?, kind: MediaKind, imdbID: String?) async -> String? {
        let scope = files ?? item.files
        let wholeItem = Set(scope.map(\.id)) == Set(item.files.map(\.id))
        let override = MatchOverride(title: title, year: year, kind: kind, imdbID: imdbID)
        removeOverrideKeys(files: scope, groupKeys: wholeItem ? item.matchKeys ?? [] : [])
        for file in scope { overrides[MatchOverride.fileKey(file.id)] = override }
        if wholeItem {
            for key in item.matchKeys ?? [] { overrides[MatchOverride.groupKey(key)] = override }
        }
        Persistence.save(overrides, to: "overrides.json")
        await rebuild()
        return itemID(containing: scope.first)
    }

    /// Vuelve a la identificación automática para `files` (por defecto, todos los del elemento).
    @discardableResult
    func clearOverride(for item: LibraryItem, files: [LibraryFile]? = nil) async -> String? {
        let scope = files ?? item.files
        let wholeItem = Set(scope.map(\.id)) == Set(item.files.map(\.id))
        removeOverrideKeys(files: scope, groupKeys: wholeItem ? item.matchKeys ?? [] : [])
        Persistence.save(overrides, to: "overrides.json")
        await rebuild()
        return itemID(containing: scope.first)
    }

    /// Mapeo que afecta a un fichero concreto (propio o heredado de su nombre detectado).
    func override(for file: LibraryFile, in item: LibraryItem) -> MatchOverride? {
        overrides[MatchOverride.fileKey(file.id)]
            ?? (item.matchKeys ?? []).lazy.compactMap { self.overrides[MatchOverride.groupKey($0)] }.first
    }

    func itemID(containing file: LibraryFile?) -> String? {
        guard let file else { return nil }
        return items.first { $0.files.contains { $0.id == file.id } }?.id
    }

    private func removeOverrideKeys(files: [LibraryFile], groupKeys: [String]) {
        for file in files { overrides[MatchOverride.fileKey(file.id)] = nil }
        for key in groupKeys { overrides[MatchOverride.groupKey(key)] = nil }
    }

    /// Recalcula el catálogo con los ficheros ya conocidos (sin volver a explorar el WebDAV).
    func rebuild() async {
        let files = items.flatMap(\.files).map(\.file)
        items = await LibraryBuilder().build(files: files, previous: items, cinemeta: cinemeta, overrides: overrides)
        saveLibrary()
    }

    func search(_ query: String, kind: MediaKind) async -> [CinemetaClient.SearchResult] {
        (try? await cinemeta.search(query, kind: kind)) ?? []
    }

    private func saveLibrary() {
        Persistence.save(LibraryCache(items: items, lastScan: lastScan), to: "library.json")
    }

    // MARK: - Progreso

    func updateProgress(fileID: String, position: Double, duration: Double) {
        guard duration > 0 else { return }
        progress[fileID] = PlaybackProgress(position: position, duration: duration, updatedAt: Date())
        Persistence.save(progress, to: "progress.json")
    }

    func markWatched(_ fileID: String, watched: Bool) {
        if watched {
            let d = progress[fileID]?.duration ?? 1
            progress[fileID] = PlaybackProgress(position: d, duration: d, updatedAt: Date())
        } else {
            progress[fileID] = nil
        }
        Persistence.save(progress, to: "progress.json")
    }
}

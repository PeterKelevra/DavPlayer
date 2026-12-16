import Foundation
import Observation
import DavCore
import os

let downloadLog = Logger(subsystem: "DavPlayer", category: "downloads")

/// Descargas en segundo plano (siguen aunque la app se cierre o el iPhone se bloquee).
/// Los ficheros se guardan en Documents/Descargas, visibles también desde la app Archivos.
@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    enum State: String, Codable { case queued, downloading, paused, completed, failed }

    struct Record: Codable, Identifiable, Hashable {
        var file: MediaFile
        var itemID: String
        var title: String
        var subtitle: String?
        var posterURL: URL?
        var relativePath: String
        var state: State
        var bytesWritten: Int64 = 0
        var totalBytes: Int64 = 0
        var errorMessage: String?
        var resumeData: Data?
        var id: String { file.id }
        var fraction: Double { totalBytes > 0 ? Double(bytesWritten) / Double(totalBytes) : 0 }
    }

    private(set) var records: [String: Record] = [:]
    /// Se pone a true al tocar la notificación de una descarga: RootView abre la pestaña Descargas.
    var openDownloadsRequested = false
    @ObservationIgnored var backgroundCompletionHandler: (() -> Void)?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private let delegate = DownloadDelegate()

    nonisolated static let downloadsDirectory: URL = {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Descargas", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init() {
        records = Persistence.load([String: Record].self, from: "downloads.json") ?? [:]
        let config = URLSessionConfiguration.background(withIdentifier: "DavPlayer.downloads")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.allowsCellularAccess = true
        config.httpMaximumConnectionsPerHost = 3
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        reconcile()
    }

    // MARK: - Consultas

    var sortedRecords: [Record] {
        records.values.sorted { ($0.title, $0.subtitle ?? "") < ($1.title, $1.subtitle ?? "") }
    }

    func record(for file: MediaFile) -> Record? { records[file.id] }

    func isDownloaded(_ file: MediaFile) -> Bool { records[file.id]?.state == .completed }

    /// Para el icono de la carátula: nil = nada descargado, true = todo, false = parcialmente.
    func downloadBadge(for item: LibraryItem) -> Bool? {
        let done = item.files.filter { isDownloaded($0.file) }.count
        if done == 0 { return nil }
        return item.kind == .movie || done == item.files.count
    }

    func localURL(for file: MediaFile) -> URL? {
        guard let r = records[file.id], r.state == .completed else { return nil }
        let url = Self.downloadsDirectory.appendingPathComponent(r.relativePath)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var usedBytes: Int64 {
        records.values.filter { $0.state == .completed }.reduce(0) { $0 + max($1.totalBytes, $1.file.size ?? 0) }
    }

    // MARK: - Acciones

    func download(_ lf: LibraryFile, of item: LibraryItem) {
        DownloadNotifier.requestAuthorizationIfNeeded()
        let file = lf.file
        guard records[file.id]?.state != .completed, records[file.id]?.state != .downloading else { return }
        let folder = Self.sanitize(item.displayName + (item.displayYear.map { " (\($0))" } ?? ""))
        let subtitle: String? = lf.episode.map { String(format: "T%02d · E%02d", lf.season ?? 1, $0) }
        var record = Record(file: file, itemID: item.id, title: item.displayName, subtitle: subtitle,
                            posterURL: item.meta?.poster, relativePath: "\(folder)/\(Self.sanitize(file.fileName))",
                            state: .queued, totalBytes: file.size ?? 0)
        if let previous = records[file.id] { record.resumeData = previous.resumeData }
        records[file.id] = record
        start(record)
        save(force: true)
    }

    func pause(_ record: Record) {
        session.getAllTasks { tasks in
            for task in tasks where Self.fileID(of: task) == record.id {
                (task as? URLSessionDownloadTask)?.cancel(byProducingResumeData: { data in
                    Task { @MainActor in
                        self.records[record.id]?.resumeData = data
                        self.records[record.id]?.state = .paused
                        self.save(force: true)
                    }
                })
            }
        }
    }

    func resume(_ record: Record) {
        guard var r = records[record.id] else { return }
        r.state = .queued
        r.errorMessage = nil
        records[record.id] = r
        start(r)
    }

    func delete(_ record: Record) {
        session.getAllTasks { tasks in
            tasks.filter { Self.fileID(of: $0) == record.id }.forEach { $0.cancel() }
        }
        let url = Self.downloadsDirectory.appendingPathComponent(record.relativePath)
        try? FileManager.default.removeItem(at: url)
        let folder = url.deletingLastPathComponent()
        if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: folder)
        }
        records[record.id] = nil
        save(force: true)
    }

    // MARK: - Interno

    private func start(_ record: Record) {
        let task: URLSessionDownloadTask
        if let data = record.resumeData {
            task = session.downloadTask(withResumeData: data)
        } else {
            guard let client = LibraryStore.shared.client(for: record.file.serverID) else {
                records[record.id]?.state = .failed
                records[record.id]?.errorMessage = "Servidor no encontrado"
                return
            }
            if LibraryStore.shared.isPasswordMissing(record.file.serverID) {
                records[record.id]?.state = .failed
                records[record.id]?.errorMessage = "Falta la contraseña del servidor «\(client.config.name)». Vuelve a escribirla en Ajustes."
                return
            }
            var request = URLRequest(url: client.url(for: record.file.path))
            request.setValue(client.authorizationHeader, forHTTPHeaderField: "Authorization")
            task = session.downloadTask(with: request)
        }
        task.taskDescription = "\(record.id)\n\(record.relativePath)"
        if record.totalBytes > 0 { task.countOfBytesClientExpectsToReceive = record.totalBytes }
        records[record.id]?.resumeData = nil
        records[record.id]?.state = .downloading
        task.resume()
    }

    /// Al arrancar, sincroniza el estado guardado con las tareas que sigan vivas en el sistema.
    private func reconcile() {
        session.getAllTasks { tasks in
            let alive = Set(tasks.compactMap(Self.fileID(of:)))
            Task { @MainActor in
                for (id, r) in self.records where r.state != .completed && !alive.contains(id) {
                    // Si el fichero ya está entero en disco (p. ej. la app se cerró justo al terminar),
                    // se da por completada en lugar de marcarla como error.
                    let url = Self.downloadsDirectory.appendingPathComponent(r.relativePath)
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
                    var fixed = r
                    if let size, size > 0, r.totalBytes == 0 || size >= r.totalBytes {
                        fixed.state = .completed
                        fixed.bytesWritten = size
                        fixed.totalBytes = max(r.totalBytes, size)
                        fixed.errorMessage = nil
                        fixed.resumeData = nil
                    } else if r.state == .downloading {
                        fixed.state = r.resumeData == nil ? .failed : .paused
                    }
                    self.records[id] = fixed
                }
                for (id, r) in self.records where r.state == .completed {
                    let url = Self.downloadsDirectory.appendingPathComponent(r.relativePath)
                    if !FileManager.default.fileExists(atPath: url.path) { self.records[id] = nil }
                }
                self.save(force: true)
            }
        }
    }

    nonisolated static func fileID(of task: URLSessionTask) -> String? {
        task.taskDescription?.components(separatedBy: "\n").first
    }

    nonisolated static func relativePath(of task: URLSessionTask) -> String? {
        let parts = task.taskDescription?.components(separatedBy: "\n") ?? []
        return parts.count > 1 ? parts[1] : nil
    }

    static func sanitize(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        return name.components(separatedBy: invalid).joined(separator: "_")
    }

    fileprivate func didProgress(id: String, written: Int64, total: Int64) {
        guard records[id] != nil else { return }
        records[id]?.bytesWritten = written
        if total > 0 { records[id]?.totalBytes = total }
        records[id]?.state = .downloading
        save(force: false)
    }

    fileprivate func didFinish(id: String, error: String?, resumeData: Data?) {
        // Se modifica una copia: leer y escribir `records` en la misma sentencia
        // viola la exclusividad de Swift y aborta la app (fallo al llegar al 100%).
        guard var r = records[id] else { return }
        if let error {
            r.state = resumeData == nil ? .failed : .paused
            r.resumeData = resumeData
            r.errorMessage = error
        } else {
            r.state = .completed
            if r.totalBytes > 0 { r.bytesWritten = r.totalBytes }
            r.errorMessage = nil
        }
        records[id] = r
        save(force: true)
        DownloadNotifier.notify(title: r.title, subtitle: r.subtitle, error: error, interrupted: resumeData != nil)
    }

    fileprivate func finishBackgroundEvents() {
        backgroundCompletionHandler?()
        backgroundCompletionHandler = nil
    }

    private func save(force: Bool) {
        guard force || Date().timeIntervalSince(lastSave) > 3 else { return }
        lastSave = Date()
        Persistence.save(records, to: "downloads.json")
    }
}

/// Delegado de URLSession (se ejecuta fuera del hilo principal).
final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = DownloadManager.fileID(of: downloadTask) else { return }
        Task { @MainActor in
            DownloadManager.shared.didProgress(id: id, written: totalBytesWritten, total: totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // El fichero temporal se borra al volver de este método: hay que moverlo ya.
        guard let id = DownloadManager.fileID(of: downloadTask),
              let rel = DownloadManager.relativePath(of: downloadTask) else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            downloadLog.error("Descarga terminada con HTTP \(http.statusCode, privacy: .public) desde \(http.url?.host() ?? "?", privacy: .public)")
            let message = http.statusCode == 401 || http.statusCode == 403
                ? "El servidor ha rechazado el usuario o la contraseña (HTTP \(http.statusCode)). Revísalos en Ajustes."
                : "Error del servidor (HTTP \(http.statusCode))"
            Task { @MainActor in DownloadManager.shared.didFinish(id: id, error: message, resumeData: nil) }
            return
        }
        let dest = DownloadManager.downloadsDirectory.appendingPathComponent(rel)
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: location, to: dest)
            // Excluir de la copia de iCloud (son ficheros enormes).
            var url = dest
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            Task { @MainActor in DownloadManager.shared.didFinish(id: id, error: error.localizedDescription, resumeData: nil) }
            return
        }
        Task { @MainActor in DownloadManager.shared.didFinish(id: id, error: nil, resumeData: nil) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = DownloadManager.fileID(of: task) else { return }
        let nsError = error as NSError
        // Cancelaciones propias (pausa o borrado) ya se gestionan en DownloadManager.
        if nsError.code == NSURLErrorCancelled { return }
        let resume = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        Task { @MainActor in
            DownloadManager.shared.didFinish(id: id, error: error.localizedDescription, resumeData: resume)
        }
    }

    /// Si el servidor pide autenticación (p. ej. tras una redirección), respondemos con las credenciales.
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        downloadLog.notice("Reto de autenticación \(challenge.protectionSpace.authenticationMethod, privacy: .public) host=\(challenge.protectionSpace.host, privacy: .public) fallos=\(challenge.previousFailureCount, privacy: .public)")
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPBasic,
              challenge.previousFailureCount == 0,
              let auth = task.originalRequest?.value(forHTTPHeaderField: "Authorization"),
              let decoded = Data(base64Encoded: String(auth.dropFirst("Basic ".count))).flatMap({ String(data: $0, encoding: .utf8) }),
              let sep = decoded.firstIndex(of: ":") else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let credential = URLCredential(user: String(decoded[..<sep]), password: String(decoded[decoded.index(after: sep)...]),
                                       persistence: .forSession)
        completionHandler(.useCredential, credential)
    }

    /// Registro de redirecciones (diagnóstico del 401).
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        downloadLog.notice("Redirección \(response.statusCode, privacy: .public): \(response.url?.host() ?? "?", privacy: .public) -> \(request.url?.host() ?? "?", privacy: .public) auth=\(request.value(forHTTPHeaderField: "Authorization") != nil, privacy: .public)")
        completionHandler(request)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in DownloadManager.shared.finishBackgroundEvents() }
    }
}

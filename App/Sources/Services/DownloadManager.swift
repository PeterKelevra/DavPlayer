import Foundation
import Observation
import DavCore
import UIKit
import os

let downloadLog = Logger(subsystem: "DavPlayer", category: "downloads")

/// Descargas en segundo plano (siguen aunque la app se cierre o el iPhone se bloquee).
/// Los ficheros se guardan en Documents/Descargas, visibles también desde la app Archivos.
///
/// Se descargan por tramos con peticiones Range y se van juntando en «<nombre>.part»: así se
/// pueden pausar y reanudar aunque el servidor (Real-Debrid) no dé a iOS datos para reanudar
/// (le faltan ETag/Last-Modified). Al pausar se pierde como mucho el tramo en curso.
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
        /// Datos de URLSession para seguir el tramo en curso (solo si el servidor lo permite).
        var resumeData: Data?
        var id: String { file.id }
        var fraction: Double { totalBytes > 0 ? Double(bytesWritten) / Double(totalBytes) : 0 }
    }

    /// Tamaño de cada tramo con la app abierta. En segundo plano se pide el resto de una vez,
    /// porque iOS puede retrasar las tareas nuevas creadas con la app en segundo plano.
    nonisolated static let chunkSize: Int64 = {
        #if DEBUG
        // Pruebas: `-debugChunkMB 8` para tramos pequeños.
        let mb = UserDefaults.standard.integer(forKey: "debugChunkMB")
        if mb > 0 { return Int64(mb) * 1024 * 1024 }
        #endif
        return 256 * 1024 * 1024
    }()

    private(set) var records: [String: Record] = [:]
    /// Se pone a true al tocar la notificación de una descarga: RootView abre la pestaña Descargas.
    var openDownloadsRequested = false
    @ObservationIgnored var backgroundCompletionHandler: (() -> Void)?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private let delegate = DownloadDelegate()
    /// Descargas reanudadas con resumeData: si el servidor ya no acepta continuar, se sigue desde el .part.
    @ObservationIgnored private var resumedFromData: Set<String> = []

    /// Si la app está en primer plano (se lee desde el hilo del delegado).
    nonisolated static let appIsActive = OSAllocatedUnfairLock(initialState: true)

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
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in
            Self.appIsActive.withLock { $0 = true }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { _ in
            Self.appIsActive.withLock { $0 = false }
        }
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
        if let existing = records[file.id], existing.state != .failed {
            if existing.state == .paused { resume(existing) }
            return
        }
        let folder = Self.sanitize(item.displayName + (item.displayYear.map { " (\($0))" } ?? ""))
        let subtitle: String? = lf.episode.map { String(format: "T%02d · E%02d", lf.season ?? 1, $0) }
        let relativePath = "\(folder)/\(Self.sanitize(file.fileName))"
        let record = Record(file: file, itemID: item.id, title: item.displayName, subtitle: subtitle,
                            posterURL: item.meta?.poster, relativePath: relativePath, state: .queued,
                            bytesWritten: Self.partSize(relativePath), totalBytes: file.size ?? 0)
        records[file.id] = record
        start(record)
        save(force: true)
    }

    /// Pausa al momento (la interfaz no espera al sistema). Lo ya juntado en el .part se conserva;
    /// si el servidor lo permite, URLSession entrega además datos para seguir el tramo en curso.
    func pause(_ record: Record) {
        guard var r = records[record.id], r.state == .downloading || r.state == .queued else { return }
        r.state = .paused
        r.errorMessage = nil
        r.bytesWritten = Self.partSize(r.relativePath)
        records[record.id] = r
        resumedFromData.remove(record.id)
        save(force: true)
        session.getAllTasks { tasks in
            for task in tasks where Self.fileID(of: task) == record.id {
                guard let download = task as? URLSessionDownloadTask else { task.cancel(); continue }
                download.cancel(byProducingResumeData: { data in
                    guard let data else { return }
                    Task { @MainActor in
                        // Si entretanto se ha reanudado o borrado, estos datos ya no sirven.
                        guard var r = self.records[record.id], r.state == .paused else { return }
                        r.resumeData = data
                        self.records[record.id] = r
                        self.save(force: true)
                    }
                })
            }
        }
    }

    /// Reanuda una pausada o reintenta una fallida, desde lo que ya haya en disco.
    func resume(_ record: Record) {
        guard var r = records[record.id], r.state == .paused || r.state == .failed else { return }
        r.state = .queued
        r.errorMessage = nil
        r.bytesWritten = Self.partSize(r.relativePath)
        records[record.id] = r
        start(r)
        save(force: true)
    }

    func delete(_ record: Record) {
        session.getAllTasks { tasks in
            tasks.filter { Self.fileID(of: $0) == record.id }.forEach { $0.cancel() }
        }
        let url = Self.downloadsDirectory.appendingPathComponent(record.relativePath)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: Self.partURL(record.relativePath))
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
        let offset = Self.partSize(record.relativePath)
        if let data = record.resumeData {
            // Los datos de reanudar son del tramo que empieza donde acaba el .part.
            task = session.downloadTask(withResumeData: data)
            task.taskDescription = Self.describe(id: record.id, relativePath: record.relativePath, offset: offset, total: record.totalBytes)
            resumedFromData.insert(record.id)
        } else {
            resumedFromData.remove(record.id)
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
            task = Self.chunkTask(session, request: request, id: record.id, relativePath: record.relativePath,
                                  offset: offset, total: record.totalBytes, foreground: true)
        }
        records[record.id]?.resumeData = nil
        records[record.id]?.state = .downloading
        records[record.id]?.bytesWritten = offset
        task.resume()
    }

    /// Tarea para el tramo que empieza en `offset` (en segundo plano, todo lo que falte).
    nonisolated static func chunkTask(_ session: URLSession, request: URLRequest, id: String, relativePath: String,
                                      offset: Int64, total: Int64, foreground: Bool) -> URLSessionDownloadTask {
        var request = request
        if total > 0 {
            let end = foreground ? min(offset + chunkSize, total) - 1 : total - 1
            request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
        } else if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        } else {
            request.setValue(nil, forHTTPHeaderField: "Range")
        }
        let task = session.downloadTask(with: request)
        task.taskDescription = describe(id: id, relativePath: relativePath, offset: offset, total: total)
        if total > 0 { task.countOfBytesClientExpectsToReceive = foreground ? min(chunkSize, total - offset) : total - offset }
        return task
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
                    } else {
                        fixed.bytesWritten = Self.partSize(r.relativePath)
                        if r.state == .downloading || r.state == .queued {
                            fixed.state = r.resumeData != nil || fixed.bytesWritten > 0 ? .paused : .failed
                            if fixed.state == .failed { fixed.errorMessage = "Descarga interrumpida" }
                        }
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

    // MARK: - Descripción de las tareas: "id \n ruta relativa \n inicio del tramo \n tamaño total"

    nonisolated static func describe(id: String, relativePath: String, offset: Int64, total: Int64) -> String {
        "\(id)\n\(relativePath)\n\(offset)\n\(total)"
    }

    nonisolated private static func field(_ task: URLSessionTask, _ index: Int) -> String? {
        let parts = task.taskDescription?.components(separatedBy: "\n") ?? []
        return parts.count > index ? parts[index] : nil
    }

    nonisolated static func fileID(of task: URLSessionTask) -> String? { field(task, 0) }
    nonisolated static func relativePath(of task: URLSessionTask) -> String? { field(task, 1) }
    nonisolated static func offset(of task: URLSessionTask) -> Int64 { field(task, 2).flatMap { Int64($0) } ?? 0 }
    nonisolated static func total(of task: URLSessionTask) -> Int64 { field(task, 3).flatMap { Int64($0) } ?? 0 }

    nonisolated static func partURL(_ relativePath: String) -> URL {
        downloadsDirectory.appendingPathComponent(relativePath + ".part")
    }

    nonisolated static func partSize(_ relativePath: String) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: partURL(relativePath).path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func sanitize(_ name: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        return name.components(separatedBy: invalid).joined(separator: "_")
    }

    // MARK: - Avisos del delegado

    fileprivate func didProgress(id: String, written: Int64, total: Int64) {
        // Avisos de progreso que llegan tarde tras pausar no deben volver a marcarla como «descargando».
        guard var r = records[id], r.state == .downloading || r.state == .queued else { return }
        r.bytesWritten = written
        if total > 0 { r.totalBytes = total }
        r.state = .downloading
        records[id] = r
        resumedFromData.remove(id)
        save(force: false)
    }

    /// Un tramo guardado en el .part; el siguiente ya está en marcha.
    fileprivate func didCommitChunk(id: String, committed: Int64, total: Int64) {
        guard var r = records[id] else { return }
        r.bytesWritten = committed
        if total > 0 { r.totalBytes = total }
        records[id] = r
        save(force: true)
    }

    fileprivate func didFinish(id: String, error: String?, resumeData: Data?) {
        // Se modifica una copia: leer y escribir `records` en la misma sentencia
        // viola la exclusividad de Swift y aborta la app (fallo al llegar al 100%).
        guard var r = records[id] else { return }
        // Pausada mientras tanto: el aviso tardío del sistema no cuenta.
        if error != nil, r.state == .paused { return }
        // Falló al reanudar con datos caducados sin recibir nada: se sigue desde el .part.
        if error != nil, resumeData == nil, resumedFromData.remove(id) != nil {
            r.resumeData = nil
            r.state = .queued
            records[id] = r
            start(r)
            save(force: true)
            return
        }
        if let error {
            r.bytesWritten = Self.partSize(r.relativePath)
            r.state = resumeData != nil || r.bytesWritten > 0 ? .paused : .failed
            r.resumeData = resumeData
            r.errorMessage = error
        } else {
            r.state = .completed
            let url = Self.downloadsDirectory.appendingPathComponent(r.relativePath)
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value {
                r.totalBytes = max(r.totalBytes, size)
            }
            r.bytesWritten = r.totalBytes
            r.errorMessage = nil
            r.resumeData = nil
        }
        records[id] = r
        save(force: true)
        DownloadNotifier.notify(title: r.title, subtitle: r.subtitle, error: error, interrupted: r.state == .paused)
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
        // Progreso del tramo + lo que ya estaba guardado.
        let offset = DownloadManager.offset(of: downloadTask)
        let known = DownloadManager.total(of: downloadTask)
        let total = known > 0 ? known : (offset == 0 && totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : 0)
        Task { @MainActor in
            DownloadManager.shared.didProgress(id: id, written: offset + totalBytesWritten, total: total)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // El fichero temporal se borra al volver de este método: hay que guardarlo ya.
        guard let id = DownloadManager.fileID(of: downloadTask),
              let rel = DownloadManager.relativePath(of: downloadTask) else { return }
        let http = downloadTask.response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        let offset = DownloadManager.offset(of: downloadTask)
        let expected = DownloadManager.total(of: downloadTask)
        let fm = FileManager.default
        let dest = DownloadManager.downloadsDirectory.appendingPathComponent(rel)
        let part = DownloadManager.partURL(rel)

        if status == 416, expected > 0, DownloadManager.partSize(rel) >= expected {
            // Ya estaba todo en el .part.
            finish(id: id, from: part, to: dest)
            return
        }
        guard (200..<300).contains(status) else {
            downloadLog.error("Descarga terminada con HTTP \(status, privacy: .public) desde \(http?.url?.host() ?? "?", privacy: .public)")
            let message = status == 401 || status == 403
                ? "El servidor ha rechazado el usuario o la contraseña (HTTP \(status)). Revísalos en Ajustes."
                : "Error del servidor (HTTP \(status))"
            Task { @MainActor in DownloadManager.shared.didFinish(id: id, error: message, resumeData: nil) }
            return
        }
        do {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard status == 206 else {
                // 200: el servidor ha mandado el fichero entero.
                try? fm.removeItem(at: part)
                finish(id: id, from: location, to: dest)
                return
            }
            let range = Self.contentRange(http?.value(forHTTPHeaderField: "Content-Range"))
            guard range.start == offset else {
                throw NSError(domain: "DavPlayer", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Respuesta inesperada del servidor (empieza en \(range.start) en lugar de \(offset))",
                ])
            }
            let committed = try Self.append(location, to: part, at: offset)
            let total = range.total ?? expected
            if total > 0, committed < total {
                // Siguiente tramo, creado ya aquí: con la app en segundo plano puede no haber otra ocasión.
                guard let original = downloadTask.originalRequest else { throw URLError(.badURL) }
                let foreground = DownloadManager.appIsActive.withLock { $0 }
                let next = DownloadManager.chunkTask(session, request: original, id: id, relativePath: rel,
                                                     offset: committed, total: total, foreground: foreground)
                next.resume()
                Task { @MainActor in DownloadManager.shared.didCommitChunk(id: id, committed: committed, total: total) }
                return
            }
            finish(id: id, from: part, to: dest)
        } catch {
            Task { @MainActor in DownloadManager.shared.didFinish(id: id, error: error.localizedDescription, resumeData: nil) }
        }
    }

    private func finish(id: String, from source: URL, to dest: URL) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: source, to: dest)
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

    /// Añade el tramo al .part a partir de `offset` y devuelve el tamaño resultante.
    private static func append(_ chunk: URL, to part: URL, at offset: Int64) throws -> Int64 {
        let fm = FileManager.default
        if offset == 0 {
            try? fm.removeItem(at: part)
            try fm.moveItem(at: chunk, to: part)
        } else {
            guard fm.fileExists(atPath: part.path) else {
                throw NSError(domain: "DavPlayer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Falta la parte ya descargada"])
            }
            let out = try FileHandle(forWritingTo: part)
            defer { try? out.close() }
            try out.truncate(atOffset: UInt64(offset))
            try out.seekToEnd()
            let input = try FileHandle(forReadingFrom: chunk)
            defer { try? input.close() }
            while let data = try input.read(upToCount: 8 * 1024 * 1024), !data.isEmpty {
                try out.write(contentsOf: data)
            }
        }
        // Que no vaya a la copia de iCloud.
        var url = part
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return (try fm.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value ?? offset
    }

    /// "bytes 0-99/1234" → (0, 1234)
    static func contentRange(_ header: String?) -> (start: Int64, total: Int64?) {
        guard let header, let spec = header.split(separator: " ").last else { return (0, nil) }
        let pieces = spec.split(separator: "/")
        let start = pieces.first?.split(separator: "-").first.flatMap { Int64($0) } ?? 0
        let total = pieces.count > 1 ? Int64(pieces[1]) : nil
        return (start, total)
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

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in DownloadManager.shared.finishBackgroundEvents() }
    }
}

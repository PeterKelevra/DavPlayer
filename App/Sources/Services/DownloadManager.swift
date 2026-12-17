import Foundation
import Observation
import DavCore
import UIKit
import os

let downloadLog = Logger(subsystem: "DavPlayer", category: "downloads")

/// Descargas en segundo plano (siguen aunque la app se cierre o el iPhone se bloquee).
/// Los ficheros se guardan en Documents/Descargas, visibles también desde la app Archivos.
///
/// Lo descargado se va guardando en «<nombre>.part» y se continúa con peticiones Range, así que
/// se puede pausar y reanudar aunque el servidor (Real-Debrid) no dé a iOS datos para reanudar
/// (le faltan ETag/Last-Modified):
/// - Con la app abierta descarga ForegroundTransfers, que escribe según llegan los datos: al pausar
///   no se pierde nada.
/// - Al pasar a segundo plano, lo que falta se pide a la sesión en segundo plano de iOS (sigue con la
///   app cerrada). Pausar esa parte pierde lo que lleve, porque iOS no deja aprovecharlo.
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

    private(set) var records: [String: Record] = [:]
    /// Se pone a true al tocar la notificación de una descarga: RootView abre la pestaña Descargas.
    var openDownloadsRequested = false
    @ObservationIgnored var backgroundCompletionHandler: (() -> Void)?
    @ObservationIgnored private var lastSave = Date.distantPast
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private let delegate = DownloadDelegate()
    /// Descargas reanudadas con resumeData: si el servidor ya no acepta continuar, se sigue desde el .part.
    @ObservationIgnored private var resumedFromData: Set<String> = []
    /// Reintentos seguidos tras cortes de red con la app abierta.
    @ObservationIgnored private var retries: [String: Int] = [:]
    @ObservationIgnored private var handoffTask: UIBackgroundTaskIdentifier = .invalid
    /// Desde dónde siguió cada descarga al pasar a segundo plano.
    @ObservationIgnored private var backgroundStart: [String: Int64] = [:]
    @ObservationIgnored private lazy var foreground = ForegroundTransfers(events: .init(
        progress: { id, written, total in
            Task { @MainActor in DownloadManager.shared.didProgress(id: id, written: written, total: total) }
        },
        completed: { id, outcome in
            Task { @MainActor in DownloadManager.shared.foregroundCompleted(id: id, outcome: outcome) }
        }))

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
        // Si iOS abre la app en segundo plano (para terminar descargas), no está activa.
        Self.appIsActive.withLock { $0 = UIApplication.shared.applicationState != .background }
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Self.appIsActive.withLock { $0 = true }
            MainActor.assumeIsolated { DownloadManager.shared.takeBackToForeground() }
        }
        // Se entrega a segundo plano al dejar de estar activa (aún en primer plano): las tareas creadas
        // con la app ya en segundo plano iOS puede tratarlas como no urgentes y retrasarlas.
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DownloadManager.shared.handOffToBackground() }
        }
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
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

    /// Pausa al momento (la interfaz no espera al sistema). Lo ya escrito en el .part se conserva;
    /// si es una tarea en segundo plano y el servidor lo permite, URLSession da datos para seguirla.
    func pause(_ record: Record) {
        guard var r = records[record.id], r.state == .downloading || r.state == .queued else { return }
        r.state = .paused
        r.errorMessage = nil
        r.bytesWritten = Self.partSize(r.relativePath)
        records[record.id] = r
        resumedFromData.remove(record.id)
        retries[record.id] = nil
        save(force: true)
        foreground.stop(id: record.id, reason: .pause)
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
        foreground.stop(id: record.id, reason: .pause)
        retries[record.id] = nil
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

    /// Petición autenticada al fichero, o nil (y la descarga marcada como fallida) si no se puede.
    private func request(for record: Record) -> URLRequest? {
        guard let client = LibraryStore.shared.client(for: record.file.serverID) else {
            records[record.id]?.state = .failed
            records[record.id]?.errorMessage = "Servidor no encontrado"
            return nil
        }
        if LibraryStore.shared.isPasswordMissing(record.file.serverID) {
            records[record.id]?.state = .failed
            records[record.id]?.errorMessage = "Falta la contraseña del servidor «\(client.config.name)». Vuelve a escribirla en Ajustes."
            return nil
        }
        var request = URLRequest(url: client.url(for: record.file.path))
        request.setValue(client.authorizationHeader, forHTTPHeaderField: "Authorization")
        return request
    }

    private func start(_ record: Record) {
        let offset = Self.partSize(record.relativePath)
        if let data = record.resumeData {
            // Datos de reanudar de una tarea en segundo plano (servidores que lo permiten).
            let task = session.downloadTask(withResumeData: data)
            task.taskDescription = Self.describe(id: record.id, relativePath: record.relativePath, offset: offset, total: record.totalBytes)
            resumedFromData.insert(record.id)
            task.resume()
        } else {
            resumedFromData.remove(record.id)
            guard let request = request(for: record) else { return }
            if Self.appIsActive.withLock({ $0 }) {
                foreground.start(id: record.id, request: request, part: Self.partURL(record.relativePath),
                                 dest: Self.downloadsDirectory.appendingPathComponent(record.relativePath),
                                 total: record.totalBytes)
            } else {
                Self.backgroundTask(session, request: request, id: record.id, relativePath: record.relativePath,
                                    offset: offset, total: record.totalBytes).resume()
            }
        }
        records[record.id]?.resumeData = nil
        records[record.id]?.state = .downloading
        records[record.id]?.bytesWritten = offset
    }

    /// Tarea en segundo plano para todo lo que falte a partir de `offset`.
    nonisolated static func backgroundTask(_ session: URLSession, request: URLRequest, id: String, relativePath: String,
                                           offset: Int64, total: Int64) -> URLSessionDownloadTask {
        var request = request
        request.setValue(offset > 0 ? "bytes=\(offset)-" : nil, forHTTPHeaderField: "Range")
        let task = session.downloadTask(with: request)
        task.taskDescription = describe(id: id, relativePath: relativePath, offset: offset, total: total)
        if total > 0 { task.countOfBytesClientExpectsToReceive = max(total - offset, 0) }
        return task
    }

    /// La app deja de estar activa: las descargas con la app abierta se paran (lo escrito se queda) y
    /// siguen en la sesión de segundo plano desde ese punto. La tarea nueva se crea ya: si la de primer
    /// plano escribe algún dato más, se descarta, porque al guardar se recorta el .part a su inicio.
    fileprivate func handOffToBackground() {
        let ids = foreground.activeIDs
        guard !ids.isEmpty else { return }
        if handoffTask == .invalid {
            handoffTask = UIApplication.shared.beginBackgroundTask(withName: "Descargas") { [weak self] in
                self?.endHandoffTask()
            }
        }
        for id in ids {
            foreground.stop(id: id, reason: .handoff)
            guard let r = records[id], r.state == .downloading, let request = request(for: r) else { continue }
            let offset = Self.partSize(r.relativePath)
            backgroundStart[id] = offset
            Self.backgroundTask(session, request: request, id: id, relativePath: r.relativePath,
                                offset: offset, total: r.totalBytes).resume()
        }
    }

    private func endHandoffTask() {
        guard handoffTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(handoffTask)
        handoffTask = .invalid
    }

    /// Lo máximo que se tira al volver a primer plano: la tarea en segundo plano no deja aprovechar lo
    /// que lleve, así que solo se cambia si ha avanzado poco (p. ej. tras mirar una notificación).
    private static let maxDiscardOnReturn: Int64 = 128 * 1024 * 1024

    /// La app vuelve a estar activa: las descargas en segundo plano que acaban de empezar pasan a primer
    /// plano, para que al pausar no se pierda nada.
    fileprivate func takeBackToForeground() {
        endHandoffTask()
        session.getAllTasks { tasks in
            Task { @MainActor in
                for task in tasks where task.state == .running {
                    guard let id = Self.fileID(of: task), let r = self.records[id], r.state == .downloading,
                          r.resumeData == nil else { continue }
                    let advanced = task.countOfBytesReceived
                    guard advanced < Self.maxDiscardOnReturn else { continue }
                    task.cancel()
                    self.backgroundStart[id] = nil
                    self.start(r)
                }
            }
        }
    }

    /// Una descarga que debería estar en marcha pero ya no tiene tarea (la app se cerró o iOS la
    /// canceló): se vuelve a lanzar desde lo guardado.
    fileprivate func reattach(id: String) {
        guard let r = records[id], r.state == .downloading || r.state == .queued,
              !foreground.isActive(id) else { return }
        downloadLog.notice("Retomando descarga interrumpida \(id.suffix(40), privacy: .public)")
        start(r)
        save(force: true)
    }

    /// Una descarga en segundo plano ha guardado su parte y la app está abierta: sigue aquí.
    fileprivate func continueInForeground(id: String) {
        guard let r = records[id], r.state == .downloading else { return }
        start(r)
    }

    fileprivate func foregroundCompleted(id: String, outcome: ForegroundTransfers.Outcome) {
        switch outcome {
        case .finished:
            retries[id] = nil
            didFinish(id: id, error: nil, resumeData: nil)
        case .cancelled:
            break   // pausa o borrado: ya está reflejado
        case .handoff:
            // La tarea en segundo plano ya se creó al entregarla.
            if foreground.activeIDs.isEmpty { endHandoffTask() }
        case .failed(let message, let retryable):
            guard let r = records[id], r.state == .downloading else { return }
            let attempt = (retries[id] ?? 0) + 1
            if retryable, attempt <= 5 {
                // Corte de red: se reintenta solo desde lo ya descargado.
                retries[id] = attempt
                records[id]?.errorMessage = "Reintentando… (\(message))"
                Task {
                    try? await Task.sleep(for: .seconds(Double(2 * attempt)))
                    if let r = self.records[id], r.state == .downloading, !self.foreground.isActive(id) { self.start(r) }
                }
            } else {
                retries[id] = nil
                didFinish(id: id, error: message, resumeData: nil)
            }
        }
    }

    /// Al arrancar, sincroniza el estado guardado con las tareas que sigan vivas en el sistema.
    private func reconcile() {
        session.getAllTasks { tasks in
            // Solo cuentan las que siguen en marcha: al cerrar la app desde el selector, iOS cancela
            // sus descargas y al volver a abrirla aún pueden aparecer aquí, ya canceladas.
            let alive = Set(tasks.filter { $0.state == .running || $0.state == .suspended }.compactMap(Self.fileID(of:)))
            Task { @MainActor in
                var interrupted: [String] = []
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
                        // Estaba descargando cuando se cerró la app: se retoma sola desde lo guardado.
                        if r.state == .downloading || r.state == .queued { interrupted.append(id) }
                    }
                    self.records[id] = fixed
                }
                for (id, r) in self.records where r.state == .completed {
                    let url = Self.downloadsDirectory.appendingPathComponent(r.relativePath)
                    if !FileManager.default.fileExists(atPath: url.path) { self.records[id] = nil }
                }
                interrupted.forEach { self.reattach(id: $0) }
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
        r.errorMessage = nil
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
        // Pausada o ya terminada mientras tanto: el aviso tardío del sistema no cuenta.
        if error != nil, r.state == .paused || r.state == .completed { return }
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
                // Faltan datos (respuesta más corta de lo pedido): se sigue desde lo guardado.
                // Con la app abierta, en primer plano; si no, otra tarea en segundo plano, creada
                // ya aquí porque con la app en segundo plano puede no haber otra ocasión.
                if DownloadManager.appIsActive.withLock({ $0 }) {
                    Task { @MainActor in
                        DownloadManager.shared.didCommitChunk(id: id, committed: committed, total: total)
                        DownloadManager.shared.continueInForeground(id: id)
                    }
                } else {
                    guard let original = downloadTask.originalRequest else { throw URLError(.badURL) }
                    DownloadManager.backgroundTask(session, request: original, id: id, relativePath: rel,
                                                   offset: committed, total: total).resume()
                    Task { @MainActor in DownloadManager.shared.didCommitChunk(id: id, committed: committed, total: total) }
                }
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
        if nsError.code == NSURLErrorCancelled {
            // Cancelada por iOS (se cerró la app desde el selector, o se desactivó la actualización en
            // segundo plano): se retoma. Las cancelaciones propias (pausa, borrado) no traen motivo.
            if nsError.userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] != nil {
                Task { @MainActor in DownloadManager.shared.reattach(id: id) }
            }
            return
        }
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

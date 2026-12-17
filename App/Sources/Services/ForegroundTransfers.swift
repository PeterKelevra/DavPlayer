import Foundation

/// Descargas mientras la app está abierta: los datos se escriben en el .part según llegan, así que
/// al pausar se conserva hasta el último byte y se reanuda con una petición Range desde ahí.
/// (Las tareas de URLSession en segundo plano no permiten esto con Real-Debrid: al cancelarlas se
/// pierde lo descargado.) Al pasar la app a segundo plano, DownloadManager las «entrega» a la
/// sesión en segundo plano para que sigan con la app cerrada.
final class ForegroundTransfers: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum StopReason { case pause, handoff }

    enum Outcome {
        /// Fichero completo y movido a su sitio.
        case finished
        /// Parada por pausa o borrado.
        case cancelled
        /// Parada para seguir en segundo plano.
        case handoff
        /// Error; `retryable` si merece la pena reintentar (cortes de red, 5xx…).
        case failed(String, retryable: Bool)
    }

    struct Events: Sendable {
        var progress: @Sendable (_ id: String, _ written: Int64, _ total: Int64) -> Void
        var completed: @Sendable (_ id: String, _ outcome: Outcome) -> Void
    }

    private final class Transfer {
        let id: String
        let part: URL
        let dest: URL
        var offset: Int64
        var total: Int64
        var written: Int64
        var handle: FileHandle?
        var lastReport = Date.distantPast
        var stopReason: StopReason?
        var failure: String?
        var alreadyComplete = false

        init(id: String, part: URL, dest: URL, offset: Int64, total: Int64) {
            self.id = id; self.part = part; self.dest = dest
            self.offset = offset; self.total = total; self.written = offset
        }
    }

    private let events: Events
    private let lock = NSLock()
    private var byTask: [Int: Transfer] = [:]
    private var tasks: [String: URLSessionDataTask] = [:]
    private var session: URLSession!

    init(events: Events) {
        self.events = events
        super.init()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "DavPlayer.foreground-downloads"
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.httpMaximumConnectionsPerHost = 3
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }

    static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Empieza (o sigue, si ya hay .part) la descarga de `request` en `part`; al acabar va a `dest`.
    func start(id: String, request: URLRequest, part: URL, dest: URL, total: Int64) {
        stop(id: id, reason: .pause)
        let offset = Self.fileSize(part)
        var request = request
        request.setValue(offset > 0 ? "bytes=\(offset)-" : nil, forHTTPHeaderField: "Range")
        // Sin compresión: los tamaños y rangos deben ser los del fichero.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: request)
        let transfer = Transfer(id: id, part: part, dest: dest, offset: offset, total: total)
        lock.withLock {
            byTask[task.taskIdentifier] = transfer
            tasks[id] = task
        }
        task.resume()
    }

    /// Para la descarga de `id` (lo ya escrito se queda en el .part). Devuelve si había una.
    @discardableResult
    func stop(id: String, reason: StopReason) -> Bool {
        let task: URLSessionDataTask? = lock.withLock {
            guard let task = tasks.removeValue(forKey: id) else { return nil }
            byTask[task.taskIdentifier]?.stopReason = reason
            return task
        }
        task?.cancel()
        return task != nil
    }

    var activeIDs: [String] { lock.withLock { Array(tasks.keys) } }

    func isActive(_ id: String) -> Bool { lock.withLock { tasks[id] != nil } }

    private func transfer(for task: URLSessionTask) -> Transfer? {
        lock.withLock { byTask[task.taskIdentifier] }
    }

    // MARK: - URLSessionDataDelegate (cola serie propia)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let t = transfer(for: dataTask) else { completionHandler(.cancel); return }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 200
        switch status {
        case 206:
            let range = Self.contentRange(http?.value(forHTTPHeaderField: "Content-Range"))
            guard range.start == t.offset else {
                t.failure = "Respuesta inesperada del servidor (empieza en \(range.start) en lugar de \(t.offset))"
                completionHandler(.cancel); return
            }
            if let total = range.total { t.total = total }
        case 200..<300:
            // El servidor manda el fichero entero (no admite Range): se empieza de cero.
            t.offset = 0
            if response.expectedContentLength > 0 { t.total = response.expectedContentLength }
        case 416 where t.total > 0 && t.offset >= t.total:
            t.alreadyComplete = true
            completionHandler(.cancel); return
        case 401, 403:
            t.failure = "El servidor ha rechazado el usuario o la contraseña (HTTP \(status)). Revísalos en Ajustes."
            completionHandler(.cancel); return
        default:
            t.failure = "Error del servidor (HTTP \(status))"
            completionHandler(.cancel); return
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: t.part.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: t.part.path) {
                fm.createFile(atPath: t.part.path, contents: nil)
                var url = t.part
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? url.setResourceValues(values)
            }
            let handle = try FileHandle(forWritingTo: t.part)
            try handle.truncate(atOffset: UInt64(t.offset))
            try handle.seekToEnd()
            t.handle = handle
            t.written = t.offset
            completionHandler(.allow)
        } catch {
            t.failure = "No se pudo escribir el fichero: \(error.localizedDescription)"
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let t = transfer(for: dataTask), let handle = t.handle else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            t.failure = "No se pudo escribir el fichero: \(error.localizedDescription)"
            dataTask.cancel()
            return
        }
        t.written += Int64(data.count)
        let now = Date()
        if now.timeIntervalSince(t.lastReport) > 0.5 {
            t.lastReport = now
            events.progress(t.id, t.written, t.total)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let t: Transfer? = lock.withLock {
            guard let t = byTask.removeValue(forKey: task.taskIdentifier) else { return nil }
            if tasks[t.id] === task { tasks[t.id] = nil }
            return t
        }
        guard let t else { return }
        try? t.handle?.synchronize()
        try? t.handle?.close()
        t.handle = nil

        let outcome: Outcome
        if t.alreadyComplete {
            outcome = finish(t)
        } else if let failure = t.failure {
            outcome = .failed(failure, retryable: false)
        } else if let reason = t.stopReason {
            outcome = reason == .handoff ? .handoff : .cancelled
        } else if let error {
            outcome = .failed(error.localizedDescription, retryable: true)
        } else if t.total > 0, t.written < t.total {
            outcome = .failed("La descarga se ha cortado", retryable: true)
        } else {
            outcome = finish(t)
        }
        events.completed(t.id, outcome)
    }

    private func finish(_ t: Transfer) -> Outcome {
        let fm = FileManager.default
        do {
            try? fm.removeItem(at: t.dest)
            try fm.moveItem(at: t.part, to: t.dest)
            var url = t.dest
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            return .finished
        } catch {
            return .failed("No se pudo guardar el fichero: \(error.localizedDescription)", retryable: false)
        }
    }

    /// Si el servidor pide autenticación (p. ej. tras una redirección), se responde con las credenciales.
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
        completionHandler(.useCredential, URLCredential(user: String(decoded[..<sep]),
                                                        password: String(decoded[decoded.index(after: sep)...]),
                                                        persistence: .forSession))
    }

    /// "bytes 0-99/1234" → (0, 1234)
    static func contentRange(_ header: String?) -> (start: Int64, total: Int64?) {
        guard let header, let spec = header.split(separator: " ").last else { return (0, nil) }
        let pieces = spec.split(separator: "/")
        let start = pieces.first?.split(separator: "-").first.flatMap { Int64($0) } ?? 0
        let total = pieces.count > 1 ? Int64(pieces[1]) : nil
        return (start, total)
    }
}

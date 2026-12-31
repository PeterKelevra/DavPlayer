import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum WebDAVError: Error, LocalizedError {
    case http(Int)
    case invalidResponse
    case unauthorized

    public var errorDescription: String? {
        switch self {
        case .http(let code): return "El servidor WebDAV respondió con el código \(code)"
        case .invalidResponse: return "Respuesta WebDAV no válida"
        case .unauthorized: return "Usuario o contraseña WebDAV incorrectos"
        }
    }
}

/// Cliente WebDAV mínimo: PROPFIND (Depth 1) y construcción de URLs autenticadas.
public final class WebDAVClient: Sendable {
    public let config: ServerConfig
    private let password: String
    private let session: URLSession

    public init(config: ServerConfig, password: String, session: URLSession = .shared) {
        self.config = config
        self.password = password
        self.session = session
    }

    public var authorizationHeader: String {
        let token = Data("\(config.username):\(password)".utf8).base64EncodedString()
        return "Basic \(token)"
    }

    /// URL de un fichero (sin credenciales; usar `authorizationHeader`).
    public func url(for path: String) -> URL {
        Self.url(base: config.baseURL, path: path)
    }

    /// URL con credenciales embebidas (user:pass@host) para reproductores externos.
    public func authenticatedURL(for path: String) -> URL {
        var comps = URLComponents(url: url(for: path), resolvingAgainstBaseURL: false)!
        comps.user = config.username
        comps.password = password
        return comps.url!
    }

    static func url(base: URL, path: String) -> URL {
        var comps = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        let basePath = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        let rel = path.hasPrefix("/") ? path : "/" + path
        // Si la ruta ya incluye la base (hrefs absolutos del servidor) no la duplicamos.
        comps.path = (basePath.isEmpty || rel.hasPrefix(basePath + "/")) ? rel : basePath + rel
        return comps.url!
    }

    public func list(_ path: String) async throws -> [DAVItem] {
        var dirPath = path.hasSuffix("/") ? path : path + "/"
        if !dirPath.hasPrefix("/") { dirPath = "/" + dirPath }
        var request = URLRequest(url: url(for: dirPath))
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop>
        <d:resourcetype/><d:getcontentlength/><d:getlastmodified/><d:getcontenttype/>
        </d:prop></d:propfind>
        """.utf8)
        request.timeoutInterval = 60

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw WebDAVError.invalidResponse }
        if http.statusCode == 401 || http.statusCode == 403 { throw WebDAVError.unauthorized }
        guard http.statusCode == 207 || http.statusCode == 200 else { throw WebDAVError.http(http.statusCode) }

        let items = try PropfindParser.parse(data)
        let selfPath = Self.normalize(url(for: dirPath).path)
        return items.filter { Self.normalize($0.path) != selfPath }
    }

    /// Resultado de explorar un servidor.
    public struct ScanResult: Sendable {
        /// Ficheros de vídeo encontrados.
        public var files: [MediaFile]
        /// Carpetas que no se pudieron leer ni tras reintentar (su contenido no está en `files`).
        public var failedFolders: [String]
        /// El primer error, para mostrarlo.
        public var firstError: String?
    }

    /// Recorre recursivamente las carpetas y devuelve los ficheros de vídeo.
    ///
    /// Una carpeta que falla (Real-Debrid a veces devuelve errores sueltos al hacer muchas peticiones
    /// seguidas) se reintenta y, si sigue fallando, se apunta en `failedFolders` y se sigue con el
    /// resto: así un fallo puntual no impide que entren los ficheros nuevos de las demás carpetas.
    /// Solo se lanza error si no se puede leer ninguna raíz (servidor caído, contraseña mal…).
    public func scanVideos(roots: [String], maxConcurrent: Int = 6,
                           progress: (@Sendable (Int) -> Void)? = nil) async throws -> ScanResult {
        var pending = roots
        var visited = Set<String>()
        var found: [MediaFile] = []
        var failed: [String] = []
        var firstError: Error?
        var foldersDone = 0
        let rootSet = Set(roots.map(Self.normalize))

        while !pending.isEmpty {
            let batch = Array(pending.prefix(maxConcurrent))
            pending.removeFirst(batch.count)
            let results = await withTaskGroup(of: (String, Result<[DAVItem], Error>).self) { group in
                for dir in batch where visited.insert(Self.normalize(dir)).inserted {
                    group.addTask { (dir, await self.listRetrying(dir)) }
                }
                var all: [(String, Result<[DAVItem], Error>)] = []
                for await r in group { all.append(r) }
                return all
            }
            for (dir, result) in results {
                foldersDone += 1
                switch result {
                case .success(let items):
                    for item in items {
                        if item.isDirectory {
                            pending.append(item.path)
                        } else if VideoExtensions.isVideo(item.name), !FilenameParser.isSample(item.name) {
                            found.append(MediaFile(serverID: config.id, path: item.path, size: item.size, modified: item.modified))
                        }
                    }
                case .failure(let error):
                    // Con la contraseña mal, o si no se puede leer una raíz, no tiene sentido seguir
                    if case WebDAVError.unauthorized = error { throw error }
                    if rootSet.contains(Self.normalize(dir)) { throw error }
                    failed.append(dir)
                    if firstError == nil { firstError = error }
                }
            }
            progress?(foldersDone)
        }
        return ScanResult(files: found, failedFolders: failed, firstError: firstError?.localizedDescription)
    }

    /// `list` con hasta 3 intentos (los errores de red o del servidor suelen ser momentáneos).
    private func listRetrying(_ dir: String) async -> Result<[DAVItem], Error> {
        var lastError: Error = WebDAVError.invalidResponse
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000) }
            do {
                return .success(try await list(dir))
            } catch WebDAVError.unauthorized {
                return .failure(WebDAVError.unauthorized)
            } catch {
                lastError = error
            }
        }
        return .failure(lastError)
    }

    public static func normalize(_ path: String) -> String {
        var p = path.removingPercentEncoding ?? path
        while p.hasSuffix("/") && p.count > 1 { p.removeLast() }
        return p
    }
}

public enum VideoExtensions {
    public static let all: Set<String> = ["mkv", "mp4", "m4v", "avi", "mov", "wmv", "ts", "m2ts", "webm", "flv", "mpg", "mpeg", "iso"]
    public static func isVideo(_ name: String) -> Bool {
        all.contains((name as NSString).pathExtension.lowercased())
    }
}

/// Parser de respuestas multistatus de PROPFIND.
final class PropfindParser: NSObject, XMLParserDelegate {
    private var items: [DAVItem] = []
    private var current: DAVItem?
    private var text = ""
    private var inResourceType = false

    static let httpDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f
    }()

    static func parse(_ data: Data) throws -> [DAVItem] {
        let delegate = PropfindParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        guard parser.parse() else { throw parser.parserError ?? WebDAVError.invalidResponse }
        return delegate.items
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
        switch elementName {
        case "response": current = DAVItem(path: "", isDirectory: false)
        case "resourcetype": inResourceType = true
        case "collection" where inResourceType: current?.isDirectory = true
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "href":
            // Puede venir como ruta o como URL absoluta, normalmente percent-encoded.
            let raw = URL(string: value)?.path(percentEncoded: true) ?? value
            let path = (value.hasPrefix("http") ? raw : value).removingPercentEncoding ?? value
            current?.path = path
            if value.hasSuffix("/") { current?.isDirectory = true }
        case "getcontentlength": current?.size = Int64(value)
        case "getlastmodified": current?.modified = Self.httpDate.date(from: value)
        case "getcontenttype": current?.contentType = value
        case "resourcetype": inResourceType = false
        case "response":
            if let c = current { items.append(c) }
            current = nil
        default: break
        }
        text = ""
    }
}

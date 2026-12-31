import Foundation
import Testing
@testable import DavCore

/// Servidor WebDAV simulado: /torrents con tres carpetas; /torrents/Mala/ falla siempre (500).
final class FakeDAV: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [String] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fake.dav" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    static func multistatus(_ dir: String, _ entries: [(String, Bool)]) -> Data {
        var xml = #"<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">"#
        xml += "<d:response><d:href>\(dir)</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>"
        for (name, isDir) in entries {
            let href = dir + (name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name) + (isDir ? "/" : "")
            xml += "<d:response><d:href>\(href)</d:href><d:propstat><d:prop>"
            xml += isDir ? "<d:resourcetype><d:collection/></d:resourcetype>" : "<d:resourcetype/><d:getcontentlength>1000</d:getcontentlength>"
            xml += "</d:prop></d:propstat></d:response>"
        }
        return Data((xml + "</d:multistatus>").utf8)
    }

    override func startLoading() {
        let path = request.url!.path(percentEncoded: false)
        Self.lock.withLock { Self.requests.append(path) }
        let dir = path.hasSuffix("/") ? path : path + "/"
        var status = 207
        var body = Data()
        switch dir {
        case "/torrents/":
            body = Self.multistatus(dir, [("Buena 1", true), ("Mala", true), ("Buena 2", true)])
        case "/torrents/Buena 1/":
            body = Self.multistatus("/torrents/Buena%201/", [("Serie S01E01.mkv", false)])
        case "/torrents/Buena 2/":
            body = Self.multistatus("/torrents/Buena%202/", [("Serie S01E02.mkv", false), ("leeme.txt", false)])
        default:
            status = 500
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct ScanTests {
    @Test func failingFolderDoesNotAbortScan() async throws {
        let conf = URLSessionConfiguration.ephemeral
        conf.protocolClasses = [FakeDAV.self]
        let server = ServerConfig(name: "Fake", baseURL: URL(string: "https://fake.dav")!, username: "u", rootPaths: ["/torrents"])
        let client = WebDAVClient(config: server, password: "p", session: URLSession(configuration: conf))
        let result = try await client.scanVideos(roots: server.rootPaths)
        #expect(Set(result.files.map(\.fileName)) == ["Serie S01E01.mkv", "Serie S01E02.mkv"])
        #expect(result.failedFolders.map(WebDAVClient.normalize) == ["/torrents/Mala"])
        #expect(result.firstError != nil)
        // La carpeta que falla se ha intentado 3 veces
        #expect(FakeDAV.requests.filter { $0.hasPrefix("/torrents/Mala") }.count == 3)
    }
}

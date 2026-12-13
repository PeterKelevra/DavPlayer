import SwiftUI
import UIKit
import CryptoKit

/// Carga de imágenes con caché en memoria y en disco, reintentos y peticiones compartidas.
/// Sustituye a AsyncImage, que no cachea ni reintenta: si una carga fallaba (p. ej. muchas
/// carátulas a la vez tras un escaneo) la imagen se quedaba en blanco hasta reiniciar la app.
actor ImageLoader {
    static let shared = ImageLoader()

    nonisolated(unsafe) private let memory = NSCache<NSURL, UIImage>()   // NSCache es thread-safe
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private let directory: URL
    private let session: URLSession

    init() {
        directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Imagenes", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        memory.countLimit = 400
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 6
        config.timeoutIntervalForRequest = 20
        config.urlCache = nil   // ya cacheamos nosotros en disco
        session = URLSession(configuration: config)
    }

    /// Imagen ya disponible en memoria (para pintarla sin parpadeo).
    nonisolated func cached(_ url: URL) -> UIImage? {
        memory.object(forKey: url as NSURL)
    }

    func image(for url: URL) async -> UIImage? {
        if let image = memory.object(forKey: url as NSURL) { return image }
        if let task = inFlight[url] { return await task.value }

        let task = Task<UIImage?, Never> { [directory, session] in
            let file = directory.appendingPathComponent(Self.cacheKey(url))
            if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
                return image
            }
            // Hasta 3 intentos con espera creciente.
            for attempt in 0..<3 {
                if Task.isCancelled { return nil }
                if attempt > 0 { try? await Task.sleep(for: .seconds(Double(attempt) * 1.5)) }
                guard let (data, response) = try? await session.data(from: url),
                      (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                      let image = UIImage(data: data) else { continue }
                try? data.write(to: file, options: .atomic)
                return image
            }
            return nil
        }
        inFlight[url] = task
        let image = await task.value
        inFlight[url] = nil
        if let image { memory.setObject(image, forKey: url as NSURL) }
        return image
    }

    private static func cacheKey(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Equivalente a AsyncImage con caché y reintentos.
struct CachedImage<Content: View, Placeholder: View>: View {
    let url: URL?
    @ViewBuilder var content: (Image) -> Content
    @ViewBuilder var placeholder: () -> Placeholder

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                content(Image(uiImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let cached = ImageLoader.shared.cached(url) { image = cached; return }
            image = nil
            image = await ImageLoader.shared.image(for: url)
        }
    }
}

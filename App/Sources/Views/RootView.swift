import SwiftUI
import DavCore

struct RootView: View {
    @Environment(LibraryStore.self) private var library
    @State private var tab = 0
    @State private var moviesPath = NavigationPath()

    var body: some View {
        @Bindable var library = library
        TabView(selection: $tab) {
            NavigationStack { HomeView() }
                .tabItem { Label("Inicio", systemImage: "house.fill") }.tag(0)
            NavigationStack(path: $moviesPath) { LibraryGridView(kind: .movie) }
                .tabItem { Label("Películas", systemImage: "film") }.tag(1)
            NavigationStack { LibraryGridView(kind: .series) }
                .tabItem { Label("Series", systemImage: "tv") }.tag(2)
            NavigationStack { DownloadsView() }
                .tabItem { Label("Descargas", systemImage: "arrow.down.circle") }.tag(3)
            NavigationStack { SettingsView() }
                .tabItem { Label("Ajustes", systemImage: "gear") }.tag(4)
        }
        #if DEBUG
        // Atajos para pruebas: `-debugTab 1` abre una pestaña; `-debugOpenItem <id|first>` abre una ficha.
        .onAppear {
            // Se leen los argumentos de este arranque (UserDefaults los conservaría entre arranques).
            let args = ProcessInfo.processInfo.arguments
            func value(_ key: String) -> String? {
                args.firstIndex(of: "-" + key).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            }
            if let t = value("debugTab").flatMap(Int.init) { tab = t }
            // `-debugDumpDav <texto>`: escribe en Documents/davdump.txt lo que hay en las carpetas
            // de primer nivel cuyo nombre contiene <texto> (también lo que no es vídeo).
            if let needle = value("debugDumpDav")?.lowercased() {
                Task {
                    var out = ""
                    for server in library.servers {
                        guard let client = library.client(for: server.id) else { continue }
                        out += "servidor \(server.name) raíces \(server.rootPaths)\n"
                        // Dos niveles: la raíz y sus carpetas (p. ej. /torrents/<torrent>)
                        var level = server.rootPaths
                        for _ in 0..<2 {
                            var next: [String] = []
                            for dir in level {
                                for entry in (try? await client.list(dir)) ?? [] {
                                    if entry.name.lowercased().contains(needle) {
                                        out += "\(entry.isDirectory ? "D" : "F") \(entry.path) \(entry.size ?? -1)\n"
                                        if entry.isDirectory {
                                            for sub in (try? await client.list(entry.path)) ?? [] {
                                                out += "   \(sub.isDirectory ? "D" : "F") \(sub.name) \(sub.size ?? -1)\n"
                                            }
                                        }
                                    } else if entry.isDirectory {
                                        next.append(entry.path)
                                    }
                                }
                            }
                            level = next
                        }
                    }
                    let url = URL.documentsDirectory.appending(path: "davdump.txt")
                    try? out.write(to: url, atomically: true, encoding: .utf8)
                }
            }
            // `-debugScan`: explora ya y deja el resultado en Documents/scan.txt.
            if args.contains("-debugScan") {
                Task {
                    await library.scan()
                    let files = library.items.flatMap(\.files)
                    let out = "error=\(library.lastError ?? "-")\nitems=\(library.items.count) ficheros=\(files.count)\n"
                        + files.map(\.file.path).sorted().joined(separator: "\n")
                    try? out.write(to: URL.documentsDirectory.appending(path: "scan.txt"), atomically: true, encoding: .utf8)
                }
            }
            if args.contains("-debugCancelDownloads") {
                DownloadManager.shared.sortedRecords.forEach { DownloadManager.shared.delete($0) }
            }
            if let id = value("debugOpenItem"),
               let item = id == "first" ? library.movies.first : library.items.first(where: { $0.id == id }) {
                tab = 1
                Task {
                    try? await Task.sleep(for: .milliseconds(600))   // esperar a que la pestaña esté montada
                    moviesPath.append(item)
                    if value("debugDownload") == "YES", let file = item.files.first {
                        DownloadManager.shared.download(file, of: item)
                        // `-debugPauseResume <s>`: pausa a los <s> segundos y reanuda 5 s después.
                        if let secs = value("debugPauseResume").flatMap(Int.init) {
                            try? await Task.sleep(for: .seconds(secs))
                            if let r = DownloadManager.shared.record(for: file.file) { DownloadManager.shared.pause(r) }
                            try? await Task.sleep(for: .seconds(5))
                            let r = DownloadManager.shared.record(for: file.file)
                            downloadLog.notice("debug pausa: estado=\(r?.state.rawValue ?? "-", privacy: .public) bytes=\(r?.bytesWritten ?? 0, privacy: .public) resumeData=\(r?.resumeData?.count ?? -1, privacy: .public) part=\(DownloadManager.partSize(r?.relativePath ?? ""), privacy: .public)")
                            if let r { DownloadManager.shared.resume(r) }
                        }
                    }
                    if value("debugPlay") == "YES", let file = item.files.first {
                        try? await Task.sleep(for: .milliseconds(600))
                        library.nowPlaying = PlaybackRequest(item: item, file: file)
                    }
                }
            }
        }
        #endif
        .onChange(of: DownloadManager.shared.openDownloadsRequested) { _, requested in
            guard requested else { return }
            tab = 3
            DownloadManager.shared.openDownloadsRequested = false
        }
        .fullScreenCover(item: $library.nowPlaying) { request in
            PlayerView(request: request)
        }
    }
}

/// Una fila de la pantalla de Inicio (también se usa para "Ver todo").
struct ItemCollection: Hashable {
    let title: String
    let itemIDs: [String]
}

/// Inicio: continuar viendo, descargados, recientes, sin ver, mejor valoradas y géneros.
struct HomeView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads

    private static let rowLimit = 20

    /// Filas de carátulas, en orden de aparición.
    private var collections: [ItemCollection] {
        let items = library.items
        var rows: [ItemCollection] = []
        func add(_ title: String, _ list: [LibraryItem]) {
            if !list.isEmpty { rows.append(ItemCollection(title: title, itemIDs: list.map(\.id))) }
        }
        func rating(_ i: LibraryItem) -> Double { Double(i.meta?.imdbRating ?? "") ?? 0 }

        add("Disponible sin conexión", items.filter { downloads.downloadBadge(for: $0) != nil })
        add("Películas recientes", library.movies)
        add("Series recientes", library.series)
        add("Sin ver", items.filter { item in item.files.allSatisfy { library.progress[$0.id] == nil } })
        add("Mejor valoradas", items.filter { rating($0) >= 7 }.sorted { rating($0) > rating($1) })

        // Géneros con al menos 3 títulos, los más numerosos primero.
        var byGenre: [String: [LibraryItem]] = [:]
        for item in items { for g in item.meta?.genres ?? [] { byGenre[Genres.displayName(g), default: []].append(item) } }
        for (genre, list) in byGenre.filter({ $0.value.count >= 3 })
            .sorted(by: { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key })
            .prefix(10) {
            add(genre, list.sorted { rating($0) > rating($1) })
        }
        return rows
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if library.servers.isEmpty {
                    ContentUnavailableView {
                        Label("Sin servidores", systemImage: "externaldrive.badge.plus")
                    } description: {
                        Text("Añade tu WebDAV (Real-Debrid, Zurg, rclone, NAS…) en Ajustes para crear el catálogo.")
                    }
                    .padding(.top, 80)
                }
                if library.isScanning {
                    HStack { ProgressView(); Text(library.scanStatus).font(.footnote).foregroundStyle(.secondary) }
                        .padding(.horizontal)
                }
                if let error = library.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                        .padding(.horizontal)
                }

                let cont = library.continueWatching
                if !cont.isEmpty {
                    rowHeader("Continuar viendo", collection: nil)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(cont, id: \.file.id) { entry in ContinueCard(item: entry.item, file: entry.file) }
                        }
                        .padding(.horizontal)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, -16)
                }

                ForEach(collections, id: \.title) { collection in
                    posterRow(collection)
                }
            }
            .padding(.vertical)
        }
        .screenHeader("Inicio") {
            Button { Task { await library.scan() } } label: { Image(systemName: "arrow.clockwise") }
                .disabled(library.isScanning)
                .accessibilityLabel("Escanear")
        }
        .navigationDestination(for: LibraryItem.self) { DetailView(itemID: $0.id) }
        .navigationDestination(for: ItemCollection.self) { CollectionGridView(collection: $0) }
        .refreshable { await library.scan() }
    }

    private func rowHeader(_ title: String, collection: ItemCollection?) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.bold())
            Spacer()
            if let collection, collection.itemIDs.count > Self.rowLimit / 2 {
                NavigationLink(value: collection) {
                    Text("Ver todo").font(.subheadline)
                }
            }
        }
        .padding(.horizontal)
    }

    private func posterRow(_ collection: ItemCollection) -> some View {
        let lookup = Dictionary(library.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let items = collection.itemIDs.prefix(Self.rowLimit).compactMap { lookup[$0] }
        return VStack(alignment: .leading, spacing: 8) {
            rowHeader(collection.title, collection: collection)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        NavigationLink(value: item) { PosterCard(item: item).frame(width: 120) }
                    }
                }
                .padding(.horizontal)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Cuadrícula completa de una fila de Inicio ("Ver todo").
struct CollectionGridView: View {
    @Environment(LibraryStore.self) private var library
    let collection: ItemCollection

    var body: some View {
        let lookup = Dictionary(library.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 16) {
                ForEach(collection.itemIDs.compactMap { lookup[$0] }) { item in
                    NavigationLink(value: item) { PosterCard(item: item) }
                        .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .navigationTitle(collection.title)
    }
}

struct ContinueCard: View {
    @Environment(LibraryStore.self) private var library
    let item: LibraryItem
    let file: LibraryFile

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button {
                library.nowPlaying = PlaybackRequest(item: item, file: file)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    ZStack(alignment: .bottom) {
                        CachedImage(url: thumbnail) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.3) }
                            .frame(width: 220, height: 124)
                            .clipped()
                        ProgressView(value: library.progress[file.id]?.fraction ?? 0).tint(.accentColor)
                            .padding(6)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    Text(item.displayName).font(.caption.bold()).lineLimit(1)
                    if let e = file.episode {
                        Text("T\(file.season ?? 1) · E\(e)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 220)
            }
            // Quitar de la fila: se borra el punto guardado (queda como sin ver)
            Button {
                library.markWatched(file.id, watched: false)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(.black.opacity(0.6), in: Circle())
                    .padding(4)
            }
            .accessibilityLabel("Quitar \(item.displayName) de Continuar viendo")
        }
    }

    private var thumbnail: URL? {
        if let e = file.episode,
           let ep = item.meta?.episodes.first(where: { $0.season == (file.season ?? 1) && $0.episode == e }),
           let thumb = ep.thumbnail { return thumb }
        return item.meta?.background ?? item.meta?.poster
    }
}

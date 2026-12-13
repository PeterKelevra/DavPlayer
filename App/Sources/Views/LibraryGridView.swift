import SwiftUI
import DavCore

struct LibraryGridView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    let kind: MediaKind

    enum Sort: String, CaseIterable { case added = "Añadidos", title = "Título", year = "Año", rating = "Valoración" }
    @State private var sort: Sort = .added
    @State private var query = ""
    @State private var onlyDownloaded = false
    @State private var genre: String?

    private var all: [LibraryItem] { kind == .movie ? library.movies : library.series }

    private var genres: [String] {
        Array(Set(all.flatMap { $0.meta?.genres ?? [] })).sorted()
    }

    private var filtered: [LibraryItem] {
        var list = all
        if !query.isEmpty {
            let q = FilenameParser.normalizedKey(query)
            list = list.filter { FilenameParser.normalizedKey($0.displayName).contains(q) }
        }
        if onlyDownloaded { list = list.filter { downloads.downloadBadge(for: $0) != nil } }
        if let genre { list = list.filter { $0.meta?.genres.contains(genre) == true } }
        switch sort {
        case .added: break
        case .title: list.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        case .year: list.sort { ($0.displayYear ?? "") > ($1.displayYear ?? "") }
        case .rating: list.sort { Double($0.meta?.imdbRating ?? "") ?? 0 > Double($1.meta?.imdbRating ?? "") ?? 0 }
        }
        return list
    }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 16) {
                ForEach(filtered) { item in
                    NavigationLink(value: item) { PosterCard(item: item) }
                        .buttonStyle(.plain)
                }
            }
            .padding()
            if filtered.isEmpty && !library.isScanning {
                ContentUnavailableView(onlyDownloaded ? "No hay nada descargado" : "Catálogo vacío",
                                       systemImage: kind == .movie ? "film" : "tv",
                                       description: Text(library.servers.isEmpty ? "Añade un servidor en Ajustes." : "Desliza hacia abajo para escanear."))
            }
        }
        .screenHeader(kind == .movie ? "Películas" : "Series") {
            Menu {
                Picker("Ordenar", selection: $sort) {
                    ForEach(Sort.allCases, id: \.self) { Text($0.rawValue) }
                }
                Toggle(isOn: $onlyDownloaded) { Label("Solo descargados", systemImage: "arrow.down.circle.fill") }
                Menu("Género") {
                    Button("Todos") { genre = nil }
                    ForEach(genres, id: \.self) { g in Button(Genres.displayName(g)) { genre = g } }
                }
            } label: {
                Image(systemName: "line.3.horizontal.decrease.circle")
            }
            .accessibilityLabel("Ordenar y filtrar")
        }
        .navigationDestination(for: LibraryItem.self) { DetailView(itemID: $0.id) }
        .searchable(text: $query, prompt: "Buscar")
        .refreshable { await library.scan() }
    }
}

/// Carátula con icono de descargado, barra de progreso, título y valoración.
struct PosterCard: View {
    @Environment(DownloadManager.self) private var downloads
    @Environment(LibraryStore.self) private var library
    let item: LibraryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Contenedor 2:3 de tamaño fijo; la imagen solo lo rellena (nunca lo ensancha).
            LinearGradient(colors: [.gray.opacity(0.4), .gray.opacity(0.15)], startPoint: .top, endPoint: .bottom)
                .aspectRatio(2/3, contentMode: .fit)
                .overlay {
                    CachedImage(url: item.meta?.poster) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Text(item.displayName).font(.caption.bold()).multilineTextAlignment(.center).padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    if let complete = downloads.downloadBadge(for: item) {
                        Image(systemName: complete ? "arrow.down.circle.fill" : "arrow.down.circle.dotted")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, complete ? Color.green : Color.orange)
                            .background(Circle().fill(.black.opacity(0.6)))
                            .padding(5)
                            .accessibilityLabel(complete ? "Descargado" : "Descargado parcialmente")
                    }
                }
                .overlay(alignment: .bottom) {
                    if item.kind == .movie, let file = item.files.first, let p = library.progress[file.id], p.fraction > 0.02 {
                        ProgressView(value: p.fraction).tint(p.isWatched ? .green : .accentColor).padding(4)
                    }
                }

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(item.displayName).font(.caption).lineLimit(1)
                Spacer(minLength: 0)
                if let rating = item.meta?.imdbRating, let value = Double(rating), value > 0 {
                    RatingBadge(value: value)
                }
            }
            if let year = item.displayYear {
                Text(year).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

/// "★ 7,8" en pequeño, con color según la nota.
struct RatingBadge: View {
    let value: Double
    var large = false

    var body: some View {
        HStack(spacing: large ? 3 : 1) {
            Image(systemName: "star.fill").font(.system(size: large ? 13 : 8))
            Text(value.formatted(.number.precision(.fractionLength(1))))
        }
        .font(large ? .headline : .caption2.bold())
        .foregroundStyle(value >= 7.5 ? Color.green : value >= 6 ? Color.yellow : Color.secondary)
        .fixedSize()
    }
}

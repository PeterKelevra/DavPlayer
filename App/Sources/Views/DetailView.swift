import SwiftUI
import DavCore

/// Ficha de película o serie.
struct DetailView: View {
    @Environment(LibraryStore.self) private var library
    @State private var itemID: String
    @State private var selectedSeason: Int?
    @State private var showMatchEditor = false
    /// Fichero de referencia: si el elemento cambia de id al reidentificarlo, la ficha lo sigue.
    @State private var anchorFileID: String?

    init(itemID: String) {
        _itemID = State(initialValue: itemID)
    }

    private var item: LibraryItem? {
        library.items.first { $0.id == itemID }
            ?? anchorFileID.flatMap { id in library.items.first { $0.files.contains { $0.id == id } } }
    }

    var body: some View {
        Group {
            if let item {
                content(item)
            } else {
                ContentUnavailableView("No disponible", systemImage: "questionmark.folder")
            }
        }
        .onAppear {
            if anchorFileID == nil { anchorFileID = item?.files.first?.id }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-debugMatchEditor") {
                Task { try? await Task.sleep(for: .milliseconds(500)); showMatchEditor = true }
            }
            #endif
        }
    }

    private func content(_ item: LibraryItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(item)
                VStack(alignment: .leading, spacing: 12) {
                    if item.kind == .movie {
                        ForEach(item.files) { file in
                            FileActionsRow(item: item, file: file, showFileName: item.files.count > 1)
                        }
                    }
                    if let description = item.meta?.description {
                        Text(description).font(.callout)
                    }
                    if let cast = item.meta?.cast, !cast.isEmpty {
                        Text("Reparto: " + cast.prefix(6).joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if item.kind == .series {
                        seasons(item)
                    }
                }
                .padding(.horizontal)
            }
        }
        .ignoresSafeArea(edges: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Menu {
                Button { showMatchEditor = true } label: { Label("Editar identificación", systemImage: "wand.and.stars") }
                if let imdb = item.meta?.imdbID, let url = URL(string: "https://www.imdb.com/title/\(imdb)/") {
                    Link(destination: url) { Label("Ver en IMDb", systemImage: "safari") }
                }
            } label: { Image(systemName: "ellipsis.circle") }
        }
        .sheet(isPresented: $showMatchEditor) {
            MatchEditorView(item: item) { newID in
                if let newID { itemID = newID }
            }
        }
    }

    private func header(_ item: LibraryItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            // El contenedor fija el tamaño; la imagen solo lo rellena (si no, una imagen panorámica
            // ensancha toda la página y el texto se sale por la derecha).
            Color.gray.opacity(0.2)
                .frame(height: 300)
                .frame(maxWidth: .infinity)
                .overlay {
                    CachedImage(url: item.meta?.background ?? item.meta?.poster) { $0.resizable().scaledToFill() }
                        placeholder: { Color.clear }
                }
                .clipped()
                .overlay(LinearGradient(colors: [.clear, .black], startPoint: .center, endPoint: .bottom))

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .bottom, spacing: 12) {
                    if let logo = item.meta?.logo {
                        CachedImage(url: logo) { $0.resizable().scaledToFit() } placeholder: { title(item) }
                            .frame(maxWidth: 240, maxHeight: 80, alignment: .leading)
                    } else {
                        title(item)
                    }
                    if let rating = item.meta?.imdbRating, let value = Double(rating), value > 0 {
                        RatingBadge(value: value, large: true)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.black.opacity(0.5), in: Capsule())
                    }
                }
                HStack(spacing: 8) {
                    if let year = item.displayYear { Text(year) }
                    if let runtime = item.meta?.runtime { Text(runtime) }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let genres = item.meta?.genres, !genres.isEmpty {
                    Text(genres.prefix(3).map(Genres.displayName).joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if item.override != nil {
                    Label("Identificación manual", systemImage: "wand.and.stars")
                        .font(.caption2).foregroundStyle(.orange)
                } else if item.meta == nil {
                    Button { showMatchEditor = true } label: {
                        Label("Sin identificar · Editar", systemImage: "questionmark.circle")
                    }
                    .font(.caption).tint(.orange)
                }
            }
            .padding()
        }
    }

    private func title(_ item: LibraryItem) -> some View {
        Text(item.displayName).font(.largeTitle.bold())
    }

    // MARK: - Series

    /// Agrupa los ficheros del mismo episodio (varias versiones): vienen ordenados por temporada y episodio.
    static func episodeGroups(_ files: [LibraryFile]) -> [[LibraryFile]] {
        var groups: [[LibraryFile]] = []
        for f in files {
            if let last = groups.last?.first, f.episode != nil, last.episode == f.episode, (last.season ?? 1) == (f.season ?? 1) {
                groups[groups.count - 1].append(f)
            } else {
                groups.append([f])
            }
        }
        return groups
    }

    private func seasons(_ item: LibraryItem) -> some View {
        let available = Array(Set(item.files.map { $0.season ?? 1 })).sorted()
        let season = selectedSeason ?? available.first ?? 1
        let files = item.files.filter { ($0.season ?? 1) == season }
        return VStack(alignment: .leading, spacing: 12) {
            if available.count > 1 {
                Picker("Temporada", selection: Binding(get: { season }, set: { selectedSeason = $0 })) {
                    ForEach(available, id: \.self) { Text("Temporada \($0)").tag($0) }
                }
                .pickerStyle(.menu)
            } else {
                Text("Temporada \(season)").font(.headline)
            }
            SeasonDownloadButton(item: item, files: files)
            ForEach(Self.episodeGroups(files), id: \.first!.id) { group in
                EpisodeRow(item: item, files: group)
                Divider()
            }
        }
    }
}

/// Un episodio: miniatura, título y sinopsis una sola vez y, debajo, una fila por fichero (versión)
/// con Reproducir, calidad, tamaño, descargar y el menú.
struct EpisodeRow: View {
    @Environment(LibraryStore.self) private var library
    let item: LibraryItem
    let files: [LibraryFile]

    private var file: LibraryFile { files[0] }

    /// Con varias versiones, la barra de la miniatura es la de la vista más recientemente.
    private var progress: LibraryStore.PlaybackProgress? {
        files.compactMap { library.progress[$0.id] }.max { $0.updatedAt < $1.updatedAt }
    }

    private var meta: EpisodeMeta? {
        item.meta?.episodes.first { $0.season == (file.season ?? 1) && $0.episode == file.episode }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                CachedImage(url: meta?.thumbnail) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.2) }
                    .frame(width: 140, height: 79)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(alignment: .bottom) {
                        if let p = progress, p.fraction > 0.02 {
                            ProgressView(value: p.fraction).tint(p.isWatched ? .green : .accentColor).padding(3)
                        }
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(file.episode ?? 0). \(meta?.name ?? file.file.fileName)").font(.subheadline.bold()).lineLimit(2)
                    if files.count > 1 {
                        Text("\(files.count) versiones").font(.caption2).foregroundStyle(.secondary)
                    }
                    if let overview = meta?.overview {
                        Text(overview).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
            }
            ForEach(files) { f in
                FileActionsRow(item: item, file: f, showFileName: false, compact: true)
            }
        }
    }
}

/// Botones de reproducir / reproductor externo / descargar para un fichero.
struct FileActionsRow: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.openURL) private var openURL
    let item: LibraryItem
    let file: LibraryFile
    var showFileName = true
    var compact = false
    @State private var showFileMatch = false

    var body: some View {
        rowContent
            .sheet(isPresented: $showFileMatch) {
                MatchEditorView(item: item, initialFiles: [file])
            }
    }

    private var rowContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showFileName {
                Text(file.file.fileName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if compact {
                // Episodios: todo en una línea, el play nunca se recorta.
                HStack(spacing: 12) {
                    playButton.controlSize(.small)
                    fileInfo
                    Spacer(minLength: 0)
                    DownloadButton(item: item, file: file, compact: true)
                    externalMenu
                }
            } else {
                // Películas: botón grande a todo el ancho y acciones secundarias debajo.
                playButton.controlSize(.large)
                if let remaining = remainingText {
                    Text(remaining).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 16) {
                    DownloadButton(item: item, file: file, compact: false)
                    externalMenu
                    Spacer(minLength: 0)
                    fileInfo
                }
            }
        }
    }

    private var playButton: some View {
        Button {
            library.nowPlaying = PlaybackRequest(item: item, file: file)
        } label: {
            // «Continuar» y «Reproducir» con el mismo ancho: se reserva el de la palabra más larga
            ZStack(alignment: .leading) {
                Label("Reproducir", systemImage: "play.fill").hidden()
                Label(playLabel, systemImage: "play.fill")
            }
                .font(compact ? .subheadline.bold() : .headline)
                .lineLimit(1)
                .fixedSize(horizontal: compact, vertical: false)
                .frame(maxWidth: compact ? nil : .infinity)
        }
        .buttonStyle(.borderedProminent)
    }

    private var fileInfo: some View {
        HStack(spacing: 6) {
            if let q = file.quality {
                Text(q).font(.caption2.bold()).padding(.horizontal, 4).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).stroke(.secondary))
            }
            if let size = file.file.size {
                Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .fixedSize()
    }

    private var remainingText: String? {
        guard let p = library.progress[file.id], !p.isWatched, p.position > 30, p.duration > 0 else { return nil }
        let minutes = Int((p.duration - p.position) / 60)
        return minutes >= 60 ? "Quedan \(minutes / 60) h \(minutes % 60) min" : "Quedan \(minutes) min"
    }

    private var playLabel: String {
        if let p = library.progress[file.id], !p.isWatched, p.position > 30 { return "Continuar" }
        return "Reproducir"
    }

    private var externalMenu: some View {
        Menu {
            if let stream = library.streamURL(for: file.file) {
                Button {
                    if let url = ExternalPlayer.vlc.launchURL(for: stream) { openURL(url) }
                } label: { Label("Abrir en VLC", systemImage: "play.rectangle") }
                Button { UIPasteboard.general.url = stream } label: { Label("Copiar enlace", systemImage: "doc.on.doc") }
            }
            Button { showFileMatch = true } label: { Label("Identificar este archivo…", systemImage: "wand.and.stars") }
            Divider()
            if library.progress[file.id]?.isWatched == true {
                Button("Marcar como no visto") { library.markWatched(file.id, watched: false) }
            } else {
                Button("Marcar como visto") { library.markWatched(file.id, watched: true) }
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(compact ? .body : .title2)
        }
    }
}

struct DownloadButton: View {
    @Environment(DownloadManager.self) private var downloads
    let item: LibraryItem
    let file: LibraryFile
    var compact = false

    var body: some View {
        let record = downloads.record(for: file.file)
        Group {
            switch record?.state {
            case .completed:
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.green)
            case .downloading, .queued:
                Button { if let record { downloads.pause(record) } } label: {
                    ZStack {
                        ProgressView(value: record?.fraction ?? 0).progressViewStyle(.circular)
                        Image(systemName: "pause.fill").font(.system(size: 9))
                    }
                }
                .accessibilityLabel("Pausar descarga")
            case .paused:
                // Anillo naranja con lo que lleva; al pulsar sigue donde iba
                Button { if let record { downloads.resume(record) } } label: {
                    ZStack {
                        ProgressView(value: record?.fraction ?? 0).progressViewStyle(.circular).tint(.orange)
                        Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.orange)
                    }
                }
                .accessibilityLabel("Reanudar descarga")
            case .failed:
                Button { if let record { downloads.resume(record) } } label: {
                    Image(systemName: "exclamationmark.arrow.circlepath").foregroundStyle(.orange)
                }
                .accessibilityLabel("Reintentar descarga")
            case nil:
                Button { downloads.download(file, of: item) } label: { Image(systemName: "arrow.down.circle") }
            }
        }
        .font(compact ? .title3 : .title2)
        .frame(width: 30, height: 30)
    }
}

struct SeasonDownloadButton: View {
    @Environment(DownloadManager.self) private var downloads
    let item: LibraryItem
    let files: [LibraryFile]

    var body: some View {
        let pending = files.filter { downloads.record(for: $0.file) == nil }
        if !pending.isEmpty {
            Button {
                pending.forEach { downloads.download($0, of: item) }
            } label: {
                Label("Descargar temporada (\(pending.count))", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.bordered)
        }
    }
}

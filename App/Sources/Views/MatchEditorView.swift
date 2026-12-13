import SwiftUI
import DavCore

/// Editar con qué nombre/año/tipo se buscan los metadatos de un elemento y, opcionalmente,
/// fijar un resultado concreto. El mapeo queda guardado y se respeta en cada escaneo.
struct MatchEditorView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    let item: LibraryItem
    /// Ficheros seleccionados al abrir (nil = todos los del elemento).
    var initialFiles: [LibraryFile]? = nil
    /// Se llama con el id del elemento tras aplicar el cambio (puede cambiar al reidentificar).
    var onSaved: (String?) -> Void = { _ in }

    @State private var selectedFiles: Set<String> = []

    @State private var title = ""
    @State private var yearText = ""
    @State private var kind: MediaKind = .movie
    @State private var results: [CinemetaClient.SearchResult] = []
    /// nil = mejor coincidencia automática para el nombre.
    @State private var selectedID: String?
    @State private var searching = false
    @State private var saving = false

    private var year: Int? { Int(yearText.trimmingCharacters(in: .whitespaces)) }
    private var scope: [LibraryFile] { item.files.filter { selectedFiles.contains($0.id) } }
    private var scopeHasOverride: Bool { scope.contains { library.override(for: $0, in: item) != nil } }
    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Identificado como") {
                    if let meta = item.meta {
                        resultRow(name: meta.name, year: meta.year, poster: meta.poster, subtitle: meta.imdbID)
                    } else {
                        Label("Sin identificar", systemImage: "questionmark.circle").foregroundStyle(.orange)
                    }
                    if scopeHasOverride {
                        Label("Mapeo manual activo", systemImage: "wand.and.stars").font(.footnote).foregroundStyle(.orange)
                    }
                }

                Section {
                    TextField("Título", text: $title)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { Task { await search() } }
                    TextField("Año (opcional)", text: $yearText)
                        .keyboardType(.numberPad)
                    Picker("Tipo", selection: $kind) {
                        Text("Película").tag(MediaKind.movie)
                        Text("Serie").tag(MediaKind.series)
                    }
                    .pickerStyle(.segmented)
                    Button {
                        Task { await search() }
                    } label: {
                        HStack { Label("Buscar", systemImage: "magnifyingglass"); if searching { Spacer(); ProgressView() } }
                    }
                    .disabled(trimmedTitle.isEmpty)
                } header: {
                    Text("Buscar metadatos como")
                } footer: {
                    Text("Cinemeta usa títulos en inglés: si no aparece, prueba con el título original o en inglés.")
                }

                Section("Resultado") {
                    Button { selectedID = nil } label: {
                        HStack {
                            Label("Mejor coincidencia automática", systemImage: "sparkles")
                            Spacer()
                            if selectedID == nil { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }
                    }
                    ForEach(results, id: \.id) { r in
                        Button { selectedID = r.id } label: {
                            HStack {
                                resultRow(name: r.name, year: r.releaseInfo, poster: r.poster.flatMap(URL.init(string:)), subtitle: r.id)
                                Spacer()
                                if selectedID == r.id { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }
                        }
                    }
                }

                Section {
                    ForEach(item.files) { f in
                        Button { toggle(f) } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: selectedFiles.contains(f.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedFiles.contains(f.id) ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(f.file.fileName).font(.caption).foregroundStyle(.primary).lineLimit(2)
                                    if let o = library.override(for: f, in: item) {
                                        Label("Buscado como «\(o.title)»", systemImage: "wand.and.stars")
                                            .font(.caption2).foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Aplicar a \(scope.count) de \(item.files.count) ficheros")
                        Spacer()
                        if item.files.count > 1 {
                            Button(scope.count == item.files.count ? "Ninguno" : "Todos") {
                                selectedFiles = scope.count == item.files.count ? [] : Set(item.files.map(\.id))
                            }
                            .font(.caption)
                        }
                    }
                } footer: {
                    if item.files.count > 1 {
                        Text("Si un torrent contiene varias películas, selecciona solo los ficheros de una de ellas: el resto conserva su identificación.")
                    }
                }

                if scopeHasOverride {
                    Section {
                        Button("Restablecer identificación automática", role: .destructive) {
                            Task {
                                saving = true
                                let id = await library.clearOverride(for: item, files: scope)
                                onSaved(id)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Identificar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Guardar") { Task { await save() } }
                            .disabled(trimmedTitle.isEmpty || scope.isEmpty)
                    }
                }
            }
            .onAppear(perform: load)
            .interactiveDismissDisabled(saving)
        }
    }

    private func resultRow(name: String, year: String?, poster: URL?, subtitle: String?) -> some View {
        HStack(spacing: 12) {
            Color.gray.opacity(0.2)
                .frame(width: 40, height: 60)
                .overlay { CachedImage(url: poster) { $0.resizable().scaledToFill() } placeholder: { Color.clear } }
                .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundStyle(.primary)
                Text([year, subtitle].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func load() {
        let initial = initialFiles ?? item.files
        selectedFiles = Set(initial.map(\.id))
        if let first = initial.first, let o = library.override(for: first, in: item) {
            title = o.title
            yearText = o.year.map(String.init) ?? ""
            kind = o.kind
            selectedID = o.imdbID
        } else if initial.count == 1, initial.count < item.files.count, let first = initial.first {
            // Un fichero suelto de una ficha con varios: partir de su propio nombre.
            let parsed = FilenameParser.parse(file: first.file)
            title = parsed.title
            yearText = parsed.year.map(String.init) ?? ""
            kind = parsed.isEpisode ? .series : .movie
            selectedID = nil
        } else {
            title = item.parsedTitle
            yearText = item.parsedYear.map(String.init) ?? ""
            kind = item.kind
            selectedID = nil
        }
        Task { await search() }
    }

    private func toggle(_ file: LibraryFile) {
        if selectedFiles.contains(file.id) { selectedFiles.remove(file.id) } else { selectedFiles.insert(file.id) }
    }

    private func search() async {
        guard !trimmedTitle.isEmpty else { return }
        searching = true
        defer { searching = false }
        let query = year.map { "\(trimmedTitle) \($0)" } ?? trimmedTitle
        var found = await library.search(trimmedTitle, kind: kind)
        if found.isEmpty, year != nil { found = await library.search(query, kind: kind) }
        results = found
        // Conserva el resultado elegido aunque no salga en esta búsqueda.
        if let id = selectedID, !results.contains(where: { $0.id == id }), let meta = item.meta, meta.imdbID == id {
            results.insert(.init(id: id, name: meta.name, releaseInfo: meta.year, poster: meta.poster?.absoluteString, type: nil), at: 0)
        }
    }

    private func save() async {
        saving = true
        let id = await library.setOverride(for: item, files: scope, title: trimmedTitle, year: year, kind: kind, imdbID: selectedID)
        onSaved(id)
        dismiss()
    }
}

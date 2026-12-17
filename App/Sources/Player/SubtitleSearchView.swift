import SwiftUI
import DavCore

/// Busca subtítulos en español e inglés para lo que se está reproduciendo.
struct SubtitleSearchView: View {
    @Environment(\.dismiss) private var dismiss
    let request: PlaybackRequest
    /// Se llama con el subtítulo guardado (.srt local) listo para cargar en el reproductor.
    let onPick: (SubtitleStore.Saved) -> Void

    @State private var store = SubtitleStore.shared
    @State private var results: [SubtitleResult] = []
    @State private var loading = true
    @State private var error: String?
    @State private var downloadingID: String?

    private var saved: [SubtitleStore.Saved] { store.savedSubtitles(for: request.file.id) }

    var body: some View {
        NavigationStack {
            List {
                if !saved.isEmpty {
                    Section("Descargados") {
                        ForEach(saved) { sub in
                            Button {
                                store.select(sub.id, for: request.file.id)
                                onPick(sub)
                                dismiss()
                            } label: {
                                row(name: sub.name, language: sub.language,
                                    trailing: store.selectedSubtitle(for: request.file.id)?.id == sub.id ? "checkmark" : nil)
                            }
                            .swipeActions {
                                Button(role: .destructive) { store.delete(sub, for: request.file.id) } label: {
                                    Label("Borrar", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                if request.item.meta == nil {
                    Label("Identifica primero el título (Editar identificación) para poder buscar subtítulos.",
                          systemImage: "questionmark.circle")
                        .foregroundStyle(.orange)
                } else if loading {
                    HStack { ProgressView(); Text("Buscando…").foregroundStyle(.secondary) }
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if results.isEmpty {
                    Text("No hay subtítulos en español ni en inglés para este título.").foregroundStyle(.secondary)
                } else {
                    ForEach(SubtitleLanguage.allCases, id: \.self) { language in
                        let list = results.filter { $0.language == language }
                        if !list.isEmpty {
                            Section("\(language.displayName) (\(list.count))") {
                                ForEach(list) { result in
                                    Button { Task { await pick(result) } } label: {
                                        row(name: result.displayName, language: nil,
                                            trailing: saved.contains { $0.id == result.id } ? "arrow.down.circle.fill" : nil,
                                            busy: downloadingID == result.id)
                                    }
                                    .disabled(downloadingID != nil)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Subtítulos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cerrar") { dismiss() } }
            .task { await search() }
        }
    }

    private func row(name: String, language: SubtitleLanguage?, trailing: String?, busy: Bool = false) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.subheadline).foregroundStyle(.primary).lineLimit(2)
                if let language { Text(language.displayName).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if busy {
                ProgressView()
            } else if let trailing {
                Image(systemName: trailing).foregroundStyle(Color.accentColor)
            }
        }
    }

    private func search() async {
        guard request.item.meta != nil else { loading = false; return }
        loading = true
        defer { loading = false }
        do {
            results = try await store.search(for: request)
        } catch {
            self.error = "No se pudo buscar: \(error.localizedDescription)"
        }
    }

    private func pick(_ result: SubtitleResult) async {
        downloadingID = result.id
        defer { downloadingID = nil }
        do {
            let sub = try await store.download(result, for: request.file.id)
            onPick(sub)
            dismiss()
        } catch {
            self.error = "No se pudo descargar el subtítulo: \(error.localizedDescription)"
        }
    }
}

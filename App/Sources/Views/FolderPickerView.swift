import SwiftUI
import DavCore

/// Explorador de carpetas del WebDAV para elegir qué escanear (selección múltiple).
struct FolderPickerView: View {
    @Environment(\.dismiss) private var dismiss
    let client: WebDAVClient
    @Binding var selection: [String]

    var body: some View {
        NavigationStack {
            FolderListView(client: client, path: "/", selection: $selection)
                .navigationDestination(for: String.self) { path in
                    FolderListView(client: client, path: path, selection: $selection)
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Hecho") { dismiss() }
                    }
                }
        }
        .safeAreaInset(edge: .bottom) {
            if !selection.isEmpty {
                Text("\(selection.count) carpeta\(selection.count == 1 ? "" : "s") seleccionada\(selection.count == 1 ? "" : "s")")
                    .font(.footnote)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
    }
}

private struct FolderListView: View {
    let client: WebDAVClient
    let path: String
    @Binding var selection: [String]

    @State private var folders: [DAVItem] = []
    @State private var videoCount = 0
    @State private var loading = true
    @State private var error: String?
    @State private var filter = ""

    private var title: String {
        path == "/" ? "Servidor" : (path.split(separator: "/").last.map(String.init) ?? path)
    }

    private var visibleFolders: [DAVItem] {
        filter.isEmpty ? folders : folders.filter { $0.name.localizedCaseInsensitiveContains(filter) }
    }

    var body: some View {
        List {
            Section {
                selectRow(path: normalized(path), label: path == "/" ? "Todo el servidor" : "Esta carpeta",
                          detail: videoCount > 0 ? "\(videoCount) vídeos aquí" : nil)
            }
            if loading {
                HStack { ProgressView(); Text("Cargando…").foregroundStyle(.secondary) }
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if folders.isEmpty {
                Text("No hay subcarpetas").foregroundStyle(.secondary)
            } else {
                Section("Subcarpetas (\(folders.count))") {
                    ForEach(visibleFolders, id: \.path) { folder in
                        NavigationLink(value: normalized(folder.path)) {
                            HStack {
                                selectionToggle(normalized(folder.path))
                                Label(folder.name, systemImage: "folder")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $filter, prompt: "Filtrar carpetas")
        .task { await load() }
        .refreshable { await load() }
    }

    private func selectRow(path: String, label: String, detail: String?) -> some View {
        Button { toggle(path) } label: {
            HStack {
                Image(systemName: selection.contains(path) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selection.contains(path) ? Color.accentColor : .secondary)
                VStack(alignment: .leading) {
                    Text(label).foregroundStyle(.primary)
                    if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func selectionToggle(_ path: String) -> some View {
        Image(systemName: selection.contains(path) ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(selection.contains(path) ? Color.accentColor : .secondary)
            .font(.title3)
            .contentShape(Rectangle())
            .onTapGesture { toggle(path) }   // tocar el círculo selecciona; tocar el nombre entra
    }

    private func toggle(_ path: String) {
        if let i = selection.firstIndex(of: path) {
            selection.remove(at: i)
        } else {
            selection.append(path)
            selection.sort()
        }
    }

    /// Rutas sin "/" final y relativas a la URL base del servidor.
    private func normalized(_ raw: String) -> String {
        var p = raw
        let basePath = client.config.baseURL.path
        if basePath.count > 1, p.hasPrefix(basePath) { p = String(p.dropFirst(basePath.count)) }
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p.hasPrefix("/") ? p : "/" + p
    }

    private func load() async {
        loading = true
        error = nil
        defer { loading = false }
        do {
            let items = try await client.list(path)
            folders = items.filter(\.isDirectory)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            videoCount = items.filter { !$0.isDirectory && VideoExtensions.isVideo($0.name) }.count
        } catch {
            self.error = error.localizedDescription
        }
    }
}

import SwiftUI
import DavCore

struct SettingsView: View {
    static let appVersion: String = {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }()

    @Environment(LibraryStore.self) private var library
    @State private var editing: ServerConfig?
    @State private var creating = false

    var body: some View {
        List {
            Section("Servidores WebDAV") {
                ForEach(library.servers) { server in
                    Button { editing = server } label: {
                        VStack(alignment: .leading) {
                            HStack {
                                Text(server.name).foregroundStyle(.primary)
                                if library.isPasswordMissing(server.id) {
                                    Label("Falta la contraseña", systemImage: "exclamationmark.triangle.fill")
                                        .font(.caption).foregroundStyle(.orange)
                                }
                            }
                            Text(server.baseURL.absoluteString + " · " + server.rootPaths.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { idx in idx.map { library.servers[$0] }.forEach(library.deleteServer) }
                Button { creating = true } label: { Label("Añadir servidor", systemImage: "plus") }
            }
            Section("Catálogo") {
                LabeledContent("Películas", value: "\(library.movies.count)")
                LabeledContent("Series", value: "\(library.series.count)")
                if let last = library.lastScan {
                    LabeledContent("Último escaneo", value: last.formatted(.relative(presentation: .named)))
                }
                Button {
                    Task { await library.scan() }
                } label: {
                    if library.isScanning {
                        HStack { ProgressView(); Text(library.scanStatus) }
                    } else {
                        Label("Escanear ahora", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(library.isScanning || library.servers.isEmpty)
            }
            Section {
                LabeledContent("Versión", value: Self.appVersion)
                Text("Metadatos: Cinemeta (IMDb). Subtítulos: OpenSubtitles. Reproducción: VLCKit.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .screenHeader("Ajustes")
        .sheet(item: $editing) { ServerEditView(server: $0, isNew: false) }
        .sheet(isPresented: $creating) {
            ServerEditView(server: ServerConfig(name: "Real-Debrid",
                                                baseURL: URL(string: "https://dav.real-debrid.com")!,
                                                username: "", rootPaths: ["/torrents"]),
                           isNew: true)
        }
    }
}

struct ServerEditView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var server: ServerConfig
    let isNew: Bool

    @State private var urlText = ""
    @State private var password = ""
    @State private var paths: [String] = []
    @State private var testResult: String?
    @State private var testing = false
    @State private var browsing = false
    @State private var showPassword = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nombre", text: $server.name)
                    TextField("URL (https://dav.real-debrid.com)", text: $urlText)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Usuario", text: $server.username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    // Con el ojo se puede ver lo escrito (la contraseña de Real-Debrid es larga)
                    HStack {
                        let placeholder = isNew ? "Contraseña WebDAV" : "Contraseña (vacío = no cambiar)"
                        Group {
                            if showPassword {
                                TextField(placeholder, text: $password)
                                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                            } else {
                                SecureField(placeholder, text: $password)
                            }
                        }
                        Button { showPassword.toggle() } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(showPassword ? "Ocultar contraseña" : "Mostrar contraseña")
                    }
                } footer: {
                    Text("Real-Debrid: la contraseña WebDAV se genera en real-debrid.com/account (no es la de tu cuenta).")
                }
                Section {
                    ForEach(paths, id: \.self) { path in
                        Label(path, systemImage: "folder.fill")
                    }
                    .onDelete { paths.remove(atOffsets: $0) }
                    Button {
                        browsing = true
                    } label: {
                        Label("Elegir carpetas…", systemImage: "folder.badge.plus")
                    }
                    .disabled(browseClient == nil)
                } header: {
                    Text("Carpetas a escanear")
                } footer: {
                    Text(browseClient == nil
                         ? "Rellena URL, usuario y contraseña para poder explorar las carpetas."
                         : "Si no eliges ninguna, se escanea todo el servidor. Desliza para quitar una carpeta.")
                }
                Section {
                    Button {
                        Task { await test() }
                    } label: {
                        HStack { Text("Probar conexión"); if testing { Spacer(); ProgressView() } }
                    }
                    if let testResult { Text(testResult).font(.footnote) }
                }
            }
            .navigationTitle(isNew ? "Nuevo servidor" : server.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        guard let config = buildConfig() else { return }
                        if library.saveServer(config, password: password.isEmpty ? nil : password) {
                            dismiss()
                            Task { await library.scan() }
                        } else {
                            testResult = "❌ No se pudo guardar la contraseña en el Llavero. Vuelve a intentarlo."
                        }
                    }
                    .disabled(buildConfig() == nil || (isNew && password.isEmpty))
                }
            }
            .onAppear {
                urlText = server.baseURL.absoluteString
                paths = server.rootPaths
            }
            .sheet(isPresented: $browsing) {
                if let client = browseClient {
                    FolderPickerView(client: client, selection: $paths)
                }
            }
        }
    }

    private func buildConfig() -> ServerConfig? {
        let trimmed = urlText.trimmingCharacters(in: .whitespaces)
        guard let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true, url.host != nil else { return nil }
        var config = server
        config.baseURL = url
        config.rootPaths = paths.isEmpty ? ["/"] : paths
        return config
    }

    /// Cliente con los datos del formulario (o la contraseña guardada si se está editando).
    private var browseClient: WebDAVClient? {
        guard let config = buildConfig(), !config.username.isEmpty else { return nil }
        let pwd = password.isEmpty ? (Credentials.get(config.id.uuidString) ?? "") : password
        return pwd.isEmpty ? nil : WebDAVClient(config: config, password: pwd)
    }

    private func test() async {
        guard let config = buildConfig() else { testResult = "URL no válida"; return }
        testing = true
        defer { testing = false }
        let pwd = password.isEmpty ? (Credentials.get(config.id.uuidString) ?? "") : password
        do {
            let count = try await library.testConnection(config, password: pwd)
            testResult = "✅ Conexión correcta · \(count) elementos en \(config.rootPaths.first ?? "/")"
        } catch {
            testResult = "❌ \(error.localizedDescription)"
        }
    }
}

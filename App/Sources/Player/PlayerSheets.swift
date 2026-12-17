import SwiftUI

/// Botón redondo grande para los controles del reproductor (fácil de pulsar).
struct PlayerCircleButton: View {
    let systemImage: String
    var size: CGFloat = 48
    var iconSize: CGFloat = 20
    var accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .semibold))
                .frame(width: size, height: size)
                .background(.ultraThinMaterial.opacity(0.9), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Panel de pistas (audio o subtítulos) con filas grandes, en vez de un menú desplegable.
struct TracksSheet: View {
    enum Kind { case audio, subtitles }

    @Environment(\.dismiss) private var dismiss
    let model: PlayerModel
    let kind: Kind
    @State private var showSearch = false

    private var tracks: [TrackOption] { kind == .audio ? model.audioTracks : model.subtitleTracks }
    private var current: Int32 { kind == .audio ? model.currentAudio : model.currentSubtitle }

    var body: some View {
        NavigationStack {
            List {
                if kind == .subtitles {
                    Section {
                        Button { showSearch = true } label: {
                            Label("Buscar subtítulos en español / inglés", systemImage: "text.magnifyingglass")
                                .font(.headline)
                                .padding(.vertical, 8)
                        }
                    } footer: {
                        Text("Se descargan y quedan guardados con este vídeo (también sin conexión).")
                    }
                }
                if kind == .subtitles {
                    SubtitleSizeSection(model: model)
                    SubtitleDelaySection(model: model)
                }
                Section(kind == .audio ? "Pistas de audio" : "Pistas de subtítulos") {
                    if tracks.isEmpty {
                        Text(kind == .audio ? "Cargando pistas…" : "Este vídeo no trae subtítulos.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(tracks) { track in
                        Button {
                            if kind == .audio { model.selectAudio(track.id) } else { model.selectSubtitle(track.id) }
                            dismiss()
                        } label: {
                            HStack {
                                Text(displayName(track)).foregroundStyle(.primary)
                                Spacer()
                                if track.id == current {
                                    Image(systemName: "checkmark").font(.headline).foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .tint(.primary)
                    }
                }
            }
            .navigationTitle(kind == .audio ? "Audio" : "Subtítulos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cerrar") { dismiss() } }
            .sheet(isPresented: $showSearch) {
                SubtitleSearchView(request: model.request) { sub in
                    model.addSubtitle(sub, select: true)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// VLC llama "Disable" a la opción de desactivar.
    private func displayName(_ track: TrackOption) -> String {
        track.id < 0 || track.name.lowercased() == "disable" ? "Desactivados" : track.name
    }
}

/// Velocidad y ajuste de imagen.
struct PlayerOptionsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: PlayerModel

    private let rates: [Float] = [0.75, 1, 1.25, 1.5, 2]

    var body: some View {
        NavigationStack {
            List {
                Section("Velocidad") {
                    Picker("Velocidad", selection: Binding(get: { model.playbackRate }, set: { model.setRate($0) })) {
                        ForEach(rates, id: \.self) { r in
                            Text(r == 1 ? "1x" : "\(r.formatted())x").tag(r)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.vertical, 6)
                }
                Section {
                    Toggle(isOn: Binding(get: { model.fillScreen }, set: { model.setFill($0) })) {
                        Label("Rellenar pantalla (recorta bordes)", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .padding(.vertical, 6)
                } header: {
                    Text("Imagen")
                } footer: {
                    Text("Con el móvil en horizontal, amplía el vídeo hasta ocupar toda la pantalla, sin barras negras, recortando lo que sobresale. En vertical el vídeo se ve siempre entero. Se recuerda para los siguientes vídeos.")
                }
            }
            .navigationTitle("Opciones")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cerrar") { dismiss() } }
        }
        .presentationDetents([.medium])
    }
}

/// Tamaño de letra de los subtítulos: cinco «A» de menor a mayor.
private struct SubtitleSizeSection: View {
    let model: PlayerModel

    var body: some View {
        Section {
            HStack(spacing: 8) {
                ForEach(SubtitleSize.allCases) { size in
                    let selected = model.subtitleSize == size
                    Button { model.setSubtitleSize(size) } label: {
                        Text("A")
                            .font(.system(size: CGFloat(13 + size.rawValue * 5), weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(selected ? Color.accentColor : Color.secondary.opacity(0.18),
                                        in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(selected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(size.name)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
        } header: {
            Text("Tamaño · \(model.subtitleSize.name)")
        } footer: {
            Text("Se recuerda para todos los vídeos. Los subtítulos con estilo propio (ASS) mantienen su tamaño.")
        }
    }
}

/// Adelantar / retrasar los subtítulos.
private struct SubtitleDelaySection: View {
    let model: PlayerModel

    private var delayText: String {
        let v = model.subtitleDelay
        if v == 0 { return "Sincronizados" }
        let amount = abs(v).formatted(.number.precision(.fractionLength(1)))
        return v > 0 ? "Retrasados \(amount) s" : "Adelantados \(amount) s"
    }

    var body: some View {
        Section {
            VStack(spacing: 12) {
                Text(delayText)
                    .font(.title3.monospacedDigit().bold())
                    .frame(maxWidth: .infinity)
                HStack(spacing: 10) {
                    step("−1 s", -1)
                    step("−0,1 s", -0.1)
                    step("+0,1 s", 0.1)
                    step("+1 s", 1)
                }
                if model.subtitleDelay != 0 {
                    Button("Volver a 0") { model.setSubtitleDelay(0) }
                        .buttonStyle(.borderless)
                }
            }
            .padding(.vertical, 6)
        } header: {
            Text("Sincronización")
        } footer: {
            Text("Si los subtítulos salen antes de que hablen, pulsa «+» (retrasar). Si salen tarde, pulsa «−» (adelantar). Se recuerda para este vídeo.")
        }
    }

    private func step(_ title: String, _ seconds: Double) -> some View {
        Button(title) { model.adjustSubtitleDelay(by: seconds) }
            .buttonStyle(.bordered)
            .font(.headline.monospacedDigit())
            .frame(maxWidth: .infinity)
    }
}

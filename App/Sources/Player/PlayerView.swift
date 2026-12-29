import SwiftUI
import UIKit

/// Vista UIKit donde VLCKit pinta el vídeo (dentro de un contenedor que avisa al cambiar de tamaño,
/// p. ej. al girar, para recalcular «Rellenar pantalla»).
struct VLCVideoSurface: UIViewRepresentable {
    let model: PlayerModel

    final class Container: UIView {
        let video = UIView()
        var onLayout: (() -> Void)?
        private var pendingRelayout: DispatchWorkItem?
        /// Al terminar un cambio de tamaño (p. ej. un giro).
        var onLayoutSettled: (() -> Void)?
        private var lastSize = CGSize.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black
            clipsToBounds = true
            isUserInteractionEnabled = false   // los toques los gestiona SwiftUI
            video.backgroundColor = .black
            video.isUserInteractionEnabled = false
            addSubview(video)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            video.frame = bounds
            onLayout?()
            guard bounds.size != lastSize else { return }
            lastSize = bounds.size
            // Al girar, se repite al acabar la animación (VLC puede tardar en enterarse del tamaño nuevo,
            // sobre todo en pausa, y quedarse con el encuadre anterior).
            pendingRelayout?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.onLayout?()
                self?.onLayoutSettled?()
            }
            pendingRelayout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
    }

    func makeUIView(context: Context) -> Container {
        let view = Container()
        // VLC da a su vista el tamaño del vídeo (p. ej. 1920 px): que no imponga su tamaño al layout.
        for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
            view.setContentHuggingPriority(.defaultLow, for: axis)
            view.setContentCompressionResistancePriority(.defaultLow, for: axis)
        }
        view.onLayout = { [weak model] in model?.applyFill(animated: false) }
        view.onLayoutSettled = { [weak model] in model?.redrawIfPaused() }
        model.attach(to: view.video)
        return view
    }

    func updateUIView(_ uiView: Container, context: Context) {}

    /// Siempre exactamente el espacio disponible, sea cual sea la resolución del vídeo.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Container, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// Crea el PlayerModel una sola vez (no en cada init de la vista).
struct PlayerView: View {
    let request: PlaybackRequest
    @State private var model: PlayerModel?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let model { PlayerContent(model: model) }
        }
        .onAppear { if model == nil { model = PlayerModel(request: request) } }
    }
}

struct PlayerContent: View {
    @Environment(\.dismiss) private var dismiss
    let model: PlayerModel
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var scrubbing: Double?
    @State private var showSubtitleSearch = false
    @State private var sheet: PlayerSheet?
    @State private var external = ExternalDisplay.shared

    enum PlayerSheet: String, Identifiable {
        case audio, subtitles, options
        var id: String { rawValue }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                VLCVideoSurface(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)

                // Capa transparente que recibe los toques (la vista de VLC se los quedaba):
                // un toque muestra/oculta los controles; doble toque salta ±10 s.
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .gesture(tapGesture(width: geo.size.width))

                if model.isOnExternalDisplay {
                    externalPlaceholder
                }
                if model.isBuffering && model.errorMessage == nil {
                    ProgressView().controlSize(.large).tint(.white)
                }
                if let error = model.errorMessage {
                    errorOverlay(error)
                }
                if showControls {
                    controls(size: geo.size)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .transition(.opacity)
                }
            }
        }
        .sheet(isPresented: $showSubtitleSearch) {
            SubtitleSearchView(request: model.request) { sub in
                model.addSubtitle(sub, select: true)
            }
        }
        .sheet(item: $sheet, onDismiss: scheduleHide) { which in
            switch which {
            case .audio: TracksSheet(model: model, kind: .audio)
            case .subtitles: TracksSheet(model: model, kind: .subtitles)
            case .options: PlayerOptionsSheet(model: model)
            }
        }
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            #if DEBUG
            let debugArgs = ProcessInfo.processInfo.arguments
            if let i = debugArgs.firstIndex(of: "-debugSubDelay"), i + 1 < debugArgs.count, let v = Double(debugArgs[i + 1]) {
                Task { try? await Task.sleep(for: .seconds(1)); model.setSubtitleDelay(v) }
            }
            // `-debugAutoSub`: descarga y activa el primer subtítulo encontrado.
            if debugArgs.contains("-debugAutoSub") {
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    if let first = try? await SubtitleStore.shared.search(for: model.request).first,
                       let sub = try? await SubtitleStore.shared.download(first, for: model.request.file.id) {
                        model.addSubtitle(sub, select: true)
                    }
                }
            }
            // `-debugSelectAudio <n>`: elige la pista de audio n (por orden) como si se tocara.
            if let i = debugArgs.firstIndex(of: "-debugSelectAudio"), i + 1 < debugArgs.count, let n = Int(debugArgs[i + 1]) {
                Task {
                    try? await Task.sleep(for: .seconds(4))
                    let real = model.audioTracks.filter { $0.id >= 0 }
                    if n < real.count { model.selectAudio(real[n].id) }
                }
            }
            if ProcessInfo.processInfo.arguments.contains("-debugSubtitles") {
                Task { try? await Task.sleep(for: .seconds(8)); open(.subtitles) }
            }
            // `-debugRotate YES|PAUSE`: gira a horizontal y luego a vertical cada 8 s (con PAUSE, antes pausa).
            if let i = debugArgs.firstIndex(of: "-debugRotate") {
                Task {
                    if i + 1 < debugArgs.count, debugArgs[i + 1] == "PAUSE" {
                        try? await Task.sleep(for: .seconds(6))
                        model.togglePlay()
                    }
                    for (delay, mask) in [(8, UIInterfaceOrientationMask.landscapeRight), (8, .portrait)] {
                        try? await Task.sleep(for: .seconds(delay))
                        let scene = UIApplication.shared.connectedScenes
                            .first { $0.session.role == .windowApplication } as? UIWindowScene
                        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
                    }
                }
            }
            if debugArgs.contains("-debugAudioSheet") {
                Task { try? await Task.sleep(for: .seconds(8)); open(.audio) }
            }
            #endif
            scheduleHide()
            UIApplication.shared.isIdleTimerDisabled = true
            updateExternalOutput()
        }
        .onChange(of: external.isConnected) { updateExternalOutput() }
        .onDisappear {
            model.stop()
            ExternalDisplay.shared.endPresenting()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    /// Con una pantalla externa conectada (AirPlay/HDMI) el vídeo va solo allí y en el iPhone
    /// quedan los controles, siempre visibles.
    private func updateExternalOutput() {
        external.refresh()
        if external.isConnected {
            model.setExternalOutput(external.beginPresenting())
            hideTask?.cancel()
            withAnimation { showControls = true }
        } else {
            model.setExternalOutput(nil)
            scheduleHide()
        }
    }

    private var externalPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "tv").font(.system(size: 56, weight: .light))
            Text("Reproduciendo en \(external.deviceName ?? "la pantalla externa")")
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white.opacity(0.7))
        .padding(.horizontal, 32)
        .allowsHitTesting(false)
    }

    // MARK: - Controles

    private func controls(size: CGSize) -> some View {
        VStack {
            HStack(spacing: 14) {
                PlayerCircleButton(systemImage: "xmark", accessibilityLabel: "Cerrar") { dismiss() }
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.request.title).font(.headline).lineLimit(1)
                    if model.isLocal {
                        Label("Descargado", systemImage: "arrow.down.circle.fill").font(.caption).foregroundStyle(.green)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                PlayerCircleButton(systemImage: "captions.bubble", accessibilityLabel: "Subtítulos") { open(.subtitles) }
                PlayerCircleButton(systemImage: "speaker.wave.2", accessibilityLabel: "Audio") { open(.audio) }
                PlayerCircleButton(systemImage: "gearshape", accessibilityLabel: "Opciones") { open(.options) }
            }
            .padding(.horizontal)
            .padding(.top, 8)

            Spacer()

            HStack(spacing: 40) {
                PlayerCircleButton(systemImage: "gobackward.10", size: 64, iconSize: 26, accessibilityLabel: "Retroceder 10 segundos") {
                    model.seek(by: -10); scheduleHide()
                }
                PlayerCircleButton(systemImage: model.isPlaying ? "pause.fill" : "play.fill", size: 84, iconSize: 38,
                                   accessibilityLabel: model.isPlaying ? "Pausa" : "Reproducir") {
                    model.togglePlay(); scheduleHide()
                }
                PlayerCircleButton(systemImage: "goforward.30", size: 64, iconSize: 26, accessibilityLabel: "Avanzar 30 segundos") {
                    model.seek(by: 30); scheduleHide()
                }
            }

            Spacer()

            PlayerProgressBar(model: model, scrubbing: $scrubbing, onEditingEnded: scheduleHide)
            .padding()
        }
        .foregroundStyle(.white)
        .background(
            LinearGradient(colors: [.black.opacity(0.7), .clear, .clear, .black.opacity(0.7)],
                           startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .allowsHitTesting(false)
        )
    }

    private func open(_ which: PlayerSheet) {
        hideTask?.cancel()          // que los controles no se oculten con el panel abierto
        sheet = which
    }

    private func errorOverlay(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle)
            Text(message).multilineTextAlignment(.center)
            Button("Cerrar") { dismiss() }.buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white)
        .padding()
    }

    private func tapGesture(width: CGFloat) -> some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in
                model.seek(by: value.location.x < width / 2 ? -10 : 10)
                if showControls { scheduleHide() }
            }
            .exclusively(before: TapGesture().onEnded { toggleControls() })
    }

    private func toggleControls() {
        // Con el vídeo en la pantalla externa, en el iPhone los controles no se ocultan
        if model.isOnExternalDisplay && showControls { return }
        withAnimation { showControls.toggle() }
        if showControls { scheduleHide() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, model.isPlaying, !model.isOnExternalDisplay, scrubbing == nil, sheet == nil, !showSubtitleSearch else { return }
            withAnimation { showControls = false }
        }
    }

    private func format(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--" }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Barra de progreso: es la única parte que cambia varias veces por segundo, así que va aparte
/// para que el resto de controles (y el menú de pistas) no se redibujen con cada tic.
private struct PlayerProgressBar: View {
    let model: PlayerModel
    @Binding var scrubbing: Double?
    let onEditingEnded: () -> Void

    var body: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(
                get: { scrubbing ?? (model.duration > 0 ? model.position / model.duration : 0) },
                set: { scrubbing = $0 }
            ), in: 0...1) { editing in
                if !editing, let s = scrubbing {
                    model.seek(toFraction: s)
                    scrubbing = nil
                }
                onEditingEnded()
            }
            .tint(.white)
            HStack {
                Text(Self.format(scrubbing.map { $0 * model.duration } ?? model.position))
                Spacer()
                Text("-" + Self.format(max(0, model.duration - model.position)))
            }
            .font(.caption.monospacedDigit())
        }
    }

    static func format(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "--:--" }
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

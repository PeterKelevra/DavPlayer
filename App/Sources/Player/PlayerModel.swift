import Foundation
import Observation
import UIKit
import AVFoundation
import VLCKitSPM
import DavCore

/// Qué reproducir: un fichero del catálogo (local si está descargado, si no en streaming).
struct PlaybackRequest: Identifiable, Hashable {
    let item: LibraryItem
    let file: LibraryFile
    var id: String { file.id }

    var title: String {
        if let e = file.episode {
            let s = file.season ?? 1
            let epName = item.meta?.episodes.first { $0.season == s && $0.episode == e }?.name
            return "\(item.displayName) · T\(s)E\(e)" + (epName.map { " · \($0)" } ?? "")
        }
        return item.displayName
    }
}

struct TrackOption: Identifiable, Hashable {
    let id: Int32
    let name: String
}

/// Audio y subtítulos elegidos en cada fichero, para volver a ponerlos al reproducirlo otra vez
/// (los subtítulos descargados los recuerda SubtitleStore).
@MainActor
enum TrackMemory {
    struct Choice: Codable {
        var audio: Int32?
        var audioName: String?
        /// Pista de subtítulos del propio vídeo (-1 = desactivados). nil = la que toque por defecto
        /// o la descargada que recuerde SubtitleStore.
        var subtitle: Int32?
        var subtitleName: String?
    }

    private static var cache: [String: Choice] = Persistence.load([String: Choice].self, from: "tracks.json") ?? [:]

    static func choice(for fileID: String) -> Choice? { cache[fileID] }

    static func update(_ fileID: String, _ change: (inout Choice) -> Void) {
        var c = cache[fileID] ?? Choice()
        change(&c)
        cache[fileID] = c
        Persistence.save(cache, to: "tracks.json")
    }
}

/// Tamaños de letra de los subtítulos. VLC los expresa como «alto del vídeo / valor»
/// (freetype-rel-fontsize): cuanto mayor el valor, más pequeña la letra.
enum SubtitleSize: Int, CaseIterable, Identifiable {
    case smallest, small, normal, large, largest
    var id: Int { rawValue }

    var vlcValue: Int { [24, 20, 16, 13, 10][rawValue] }
    var name: String { ["Muy pequeño", "Pequeño", "Normal", "Grande", "Muy grande"][rawValue] }

    static var saved: SubtitleSize {
        get {
            let defaults = UserDefaults.standard
            guard defaults.object(forKey: "subtitleSize") != nil else { return .normal }
            return SubtitleSize(rawValue: defaults.integer(forKey: "subtitleSize")) ?? .normal
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "subtitleSize") }
    }
}

/// Envuelve VLCMediaPlayer (VLCKit), que reproduce prácticamente cualquier formato:
/// MKV, HEVC/H.265, AV1, DTS, TrueHD, AC3, subtítulos ASS/SRT/PGS integrados…
@MainActor
@Observable
final class PlayerModel: NSObject {
    let request: PlaybackRequest
    let isLocal: Bool

    var isPlaying = false
    var isBuffering = true
    var position: Double = 0      // segundos
    var duration: Double = 0      // segundos
    var audioTracks: [TrackOption] = []
    var subtitleTracks: [TrackOption] = []
    var currentAudio: Int32 = -1
    var currentSubtitle: Int32 = -1
    var fillScreen = UserDefaults.standard.bool(forKey: "playerFillScreen")
    var subtitleSize = SubtitleSize.saved
    var errorMessage: String?
    var playbackRate: Float = 1
    /// Desfase de subtítulos en segundos (+ = aparecen más tarde, − = antes).
    var subtitleDelay: Double = 0

    @ObservationIgnored let player = VLCMediaPlayer()
    @ObservationIgnored private var lastProgressSave = Date.distantPast
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var didLoadSavedSubtitles = false
    /// Vista en la que pinta VLC ahora mismo (la del iPhone o la de la pantalla externa).
    @ObservationIgnored private weak var videoView: UIView?
    /// La vista del vídeo en el iPhone.
    @ObservationIgnored private weak var phoneView: UIView?
    /// El vídeo se ve en la pantalla externa (AirPlay/HDMI) y en el iPhone solo quedan los controles.
    private(set) var isOnExternalDisplay = false
    /// Tamaño del vídeo con el que se calculó el relleno (hasta conocerlo, VLC da 0×0).
    @ObservationIgnored private var appliedVideoSize = CGSize.zero
    /// Subtítulos descargados que se han añadido a VLC y aún no tienen pista (VLC las llama «Track N»).
    @ObservationIgnored private var pendingExternal: [SubtitleStore.Saved] = []
    /// Pista de VLC → subtítulo descargado que contiene.
    @ObservationIgnored private var externalTracks: [Int32: SubtitleStore.Saved] = [:]
    @ObservationIgnored private var knownSubtitleIDs: Set<Int32> = []
    @ObservationIgnored private var restoredAudio = false
    @ObservationIgnored private var restoredSubtitle = false

    init(request: PlaybackRequest) {
        self.request = request
        let local = DownloadManager.shared.localURL(for: request.file.file)
        self.isLocal = local != nil
        super.init()

        guard let url = local ?? LibraryStore.shared.streamURL(for: request.file.file) else {
            errorMessage = "No se puede construir la URL del vídeo"
            return
        }
        let media = VLCMedia(url: url)
        // Más caché de red para streams 4K remotos (ms).
        media.addOption(":network-caching=\(isLocal ? 300 : 3000)")
        media.addOption(":file-caching=300")
        media.addOption(":freetype-rel-fontsize=\(SubtitleSize.saved.vlcValue)")
        if let saved = LibraryStore.shared.progress[request.file.id], !saved.isWatched, saved.position > 30 {
            media.addOption(":start-time=\(Int(saved.position - 5))")
        }
        player.media = media
        player.delegate = self
    }

    func attach(to view: UIView) {
        phoneView = view
        videoView = isOnExternalDisplay ? videoView : view
        player.drawable = videoView
        if !didStart {
            didStart = true
            // La sesión de audio debe estar activa; si no, iOS puede silenciar la salida de VLC.
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
            try? session.setActive(true)
            applySubtitleSize()
            player.play()
        }
    }

    func togglePlay() {
        if player.isPlaying { player.pause() } else { player.play() }
    }

    func seek(by seconds: Int32) {
        if seconds >= 0 { player.jumpForward(seconds) } else { player.jumpBackward(-seconds) }
    }

    func seek(toFraction fraction: Double) {
        player.position = Float(max(0, min(1, fraction)))
        position = fraction * duration
    }

    func selectAudio(_ index: Int32) {
        player.currentAudioTrackIndex = index
        currentAudio = index
        let name = audioTracks.first { $0.id == index }?.name
        TrackMemory.update(request.file.id) { $0.audio = index; $0.audioName = name }
    }

    func selectSubtitle(_ index: Int32) {
        player.currentVideoSubTitleIndex = index
        currentSubtitle = index
        if let external = externalTracks[index] {
            // Uno descargado: lo recuerda SubtitleStore (se vuelve a cargar al reproducir).
            SubtitleStore.shared.select(external.id, for: request.file.id)
            TrackMemory.update(request.file.id) { $0.subtitle = nil; $0.subtitleName = nil }
        } else {
            SubtitleStore.shared.select(nil, for: request.file.id)
            let name = subtitleTracks.first { $0.id == index }?.name
            TrackMemory.update(request.file.id) { $0.subtitle = index; $0.subtitleName = name }
        }
    }

    /// Adelanta (negativo) o retrasa (positivo) los subtítulos y lo recuerda para este fichero.
    func setSubtitleDelay(_ seconds: Double) {
        let value = (max(-60, min(60, seconds)) * 10).rounded() / 10   // pasos de 0,1 s, ±60 s
        subtitleDelay = value
        player.currentVideoSubTitleDelay = Int(value * 1_000_000)      // VLC usa microsegundos
        SubtitleStore.shared.setDelay(value, for: request.file.id)
    }

    func adjustSubtitleDelay(by seconds: Double) {
        setSubtitleDelay(subtitleDelay + seconds)
    }

    func setRate(_ rate: Float) {
        player.rate = rate
        playbackRate = rate
    }

    /// Tamaño de letra de los subtítulos (se recuerda para todos los vídeos). No afecta a los
    /// subtítulos con estilos propios (ASS/SSA), que traen su tamaño.
    func setSubtitleSize(_ size: SubtitleSize) {
        subtitleSize = size
        SubtitleSize.saved = size
        applySubtitleSize()
    }

    /// Lleva el vídeo a la pantalla externa (`view`) o lo devuelve al iPhone (nil).
    func setExternalOutput(_ view: UIView?) {
        guard let target = view ?? phoneView, target !== videoView else { return }
        isOnExternalDisplay = view != nil
        videoView = target
        player.drawable = target
        applyFill()
        redrawIfPaused()
    }

    /// VLCKit lo tiene pero no lo publica en sus cabeceras (la app oficial de VLC lo usa igual).
    private func applySubtitleSize() {
        let selector = NSSelectorFromString("setTextRendererFontSize:")
        guard player.responds(to: selector) else { return }
        player.perform(selector, with: NSNumber(value: subtitleSize.vlcValue))
    }

    /// Ajustar (barras negras) o rellenar la pantalla recortando. Se recuerda para los siguientes vídeos.
    func setFill(_ fill: Bool) {
        fillScreen = fill
        UserDefaults.standard.set(fill, forKey: "playerFillScreen")
        applyFill(animated: true)
    }

    /// Para rellenar se usa el factor de escala de VLC (como la app oficial de VLC): amplía el vídeo
    /// lo justo para cubrir la pantalla y recorta lo que sobra, con los subtítulos a su tamaño normal.
    /// Solo en horizontal: en vertical rellenar recortaría casi todo el vídeo, así que se ve entero.
    /// 0 = encajar (automático).
    func applyFill(animated: Bool = false) {
        guard let view = videoView else { return }
        var factor: Float = 0
        let video = player.videoSize
        let box = view.bounds.size
        appliedVideoSize = video
        if fillScreen, video.width > 0, video.height > 0, box.width > box.height, box.height > 0 {
            let videoRatio = video.width / video.height
            let boxRatio = box.width / box.height
            if abs(videoRatio - boxRatio) > 0.01 {
                let points = videoRatio < boxRatio ? box.width / video.width : box.height / video.height
                // VLC trabaja en píxeles: puntos × densidad de la pantalla (3 en los iPhone actuales).
                let density = view.window?.screen.scale ?? view.traitCollection.displayScale
                factor = Float(points * max(density, 1))
            }
        }
        if abs(player.scaleFactor - factor) > 0.001 { player.scaleFactor = factor }
    }

    /// En pausa VLC no vuelve a pintar el fotograma al cambiar el tamaño de la vista (al girar el
    /// móvil) y se queda con el encuadre anterior: se fuerza pintando el siguiente fotograma.
    func redrawIfPaused() {
        guard !player.isPlaying, player.state == .paused else { return }
        player.gotoNextFrame()
    }

    /// Añade un subtítulo descargado y, si `select`, lo activa.
    func addSubtitle(_ sub: SubtitleStore.Saved, select: Bool) {
        if select { TrackMemory.update(request.file.id) { $0.subtitle = nil; $0.subtitleName = nil } }
        if let existing = externalTracks.first(where: { $0.value.id == sub.id })?.key {
            // Ya estaba cargado: solo se activa.
            if select { selectSubtitle(existing) }
            return
        }
        pendingExternal.append(sub)
        player.addPlaybackSlave(SubtitleStore.shared.localURL(sub), type: .subtitle, enforce: select)
        // VLC tarda un momento en registrar la pista nueva.
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            refreshTracks()
        }
    }

    /// Carga los subtítulos descargados antes para este fichero (activando el último elegido).
    private func loadSavedSubtitles() {
        guard !didLoadSavedSubtitles else { return }
        didLoadSavedSubtitles = true
        let store = SubtitleStore.shared
        let savedDelay = store.delay(for: request.file.id)
        if savedDelay != 0 {
            subtitleDelay = savedDelay
            player.currentVideoSubTitleDelay = Int(savedDelay * 1_000_000)
        }
        let selectedID = store.selectedSubtitle(for: request.file.id)?.id
        for sub in store.savedSubtitles(for: request.file.id) {
            let url = store.localURL(sub)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            pendingExternal.append(sub)
            player.addPlaybackSlave(url, type: .subtitle, enforce: sub.id == selectedID)
        }
        if selectedID != nil { restoredSubtitle = true }
    }

    func stop() {
        saveProgress(force: true)
        player.stop()
        player.drawable = nil
    }

    private func refreshTracks() {
        func tracks(_ names: [Any]?, _ indexes: [Any]?) -> [TrackOption] {
            let n = (names as? [String]) ?? []
            let i = (indexes as? [NSNumber]) ?? []
            return zip(i, n).map { TrackOption(id: $0.int32Value, name: $1) }
        }
        let audio = tracks(player.audioTrackNames, player.audioTrackIndexes)
        var subs = tracks(player.videoSubTitlesNames, player.videoSubTitlesIndexes)
        // Las pistas nuevas que aparecen tras añadir subtítulos descargados son esos (en el mismo
        // orden): se les pone su nombre en vez del «Track N» de VLC.
        for track in subs where track.id >= 0 && !knownSubtitleIDs.contains(track.id) {
            knownSubtitleIDs.insert(track.id)
            if !pendingExternal.isEmpty { externalTracks[track.id] = pendingExternal.removeFirst() }
        }
        subs = subs.map { track in
            guard let sub = externalTracks[track.id] else { return track }
            let language = sub.language?.displayName ?? sub.lang.uppercased()
            return TrackOption(id: track.id, name: "\(language) · \(sub.name) (descargado)")
        }
        if audio != audioTracks {
            audioTracks = audio
        }
        if subs != subtitleTracks {
            subtitleTracks = subs
        }

        if currentAudio != player.currentAudioTrackIndex { currentAudio = player.currentAudioTrackIndex }
        if currentSubtitle != player.currentVideoSubTitleIndex { currentSubtitle = player.currentVideoSubTitleIndex }
        restoreChoices()
    }

    /// Vuelve a poner el audio y los subtítulos elegidos la última vez en este fichero.
    /// Se busca por número de pista y, si no cuadra, por nombre.
    private func restoreChoices() {
        guard let choice = TrackMemory.choice(for: request.file.id) else {
            restoredAudio = true; restoredSubtitle = true
            return
        }
        func match(_ tracks: [TrackOption], _ id: Int32?, _ name: String?) -> Int32? {
            if let id, let t = tracks.first(where: { $0.id == id }), name == nil || t.name == name { return t.id }
            if let name, let t = tracks.first(where: { $0.name == name }) { return t.id }
            return id.flatMap { id in tracks.first { $0.id == id }?.id }
        }
        if !restoredAudio, !audioTracks.isEmpty {
            restoredAudio = true
            if let id = match(audioTracks, choice.audio, choice.audioName), id != currentAudio {
                player.currentAudioTrackIndex = id
                currentAudio = id
            }
        }
        if !restoredSubtitle, let wanted = choice.subtitle {
            if wanted < 0 {
                restoredSubtitle = true
                if currentSubtitle >= 0 { player.currentVideoSubTitleIndex = -1; currentSubtitle = -1 }
            } else if subtitleTracks.contains(where: { $0.id >= 0 }) {
                restoredSubtitle = true
                if let id = match(subtitleTracks, wanted, choice.subtitleName), id != currentSubtitle {
                    player.currentVideoSubTitleIndex = id
                    currentSubtitle = id
                }
            }
        } else if choice.subtitle == nil {
            restoredSubtitle = true
        }
    }

    private func saveProgress(force: Bool) {
        guard duration > 0, force || Date().timeIntervalSince(lastProgressSave) > 10 else { return }
        lastProgressSave = Date()
        LibraryStore.shared.updateProgress(fileID: request.file.id, position: position, duration: duration)
    }

    fileprivate func handleStateChange() {
        switch player.state {
        case .buffering, .opening:
            let buffering = !player.isPlaying
            if isBuffering != buffering { isBuffering = buffering }
        case .playing:
            isBuffering = false
            // Primero las pistas del propio vídeo, para no confundirlas con los subtítulos descargados.
            refreshTracks()
            loadSavedSubtitles()
            applyFill(animated: false)
        case .error:
            errorMessage = "Error al reproducir. Comprueba la conexión con el servidor WebDAV."
        case .ended:
            saveProgress(force: true)
        default: break
        }
        if isPlaying != player.isPlaying { isPlaying = player.isPlaying }
    }

    fileprivate func handleTimeChange() {
        if isBuffering { isBuffering = false }
        position = Double(player.time.intValue) / 1000
        if let length = player.media?.length.intValue, length > 0 {
            let d = Double(length) / 1000
            if d != duration { duration = d }
        }
        if audioTracks.isEmpty || !restoredAudio || !restoredSubtitle || !pendingExternal.isEmpty || !didLoadSavedSubtitles {
            refreshTracks()
        }
        // VLC no siempre avisa del estado «reproduciendo»: los descargados se cargan en cuanto
        // se conocen las pistas del propio vídeo (para no confundirlas con ellos).
        if !didLoadSavedSubtitles, !audioTracks.isEmpty || !subtitleTracks.isEmpty || position > 2 {
            loadSavedSubtitles()
        }
        if player.videoSize != appliedVideoSize { applyFill() }
        saveProgress(force: false)
    }
}

extension PlayerModel: VLCMediaPlayerDelegate {
    nonisolated func mediaPlayerStateChanged(_ aNotification: Notification) {
        Task { @MainActor in self.handleStateChange() }
    }

    nonisolated func mediaPlayerTimeChanged(_ aNotification: Notification) {
        Task { @MainActor in self.handleTimeChange() }
    }
}

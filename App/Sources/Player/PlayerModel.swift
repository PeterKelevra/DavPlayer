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
    var fillScreen = false
    var errorMessage: String?
    var playbackRate: Float = 1
    /// Desfase de subtítulos en segundos (+ = aparecen más tarde, − = antes).
    var subtitleDelay: Double = 0

    @ObservationIgnored let player = VLCMediaPlayer()
    @ObservationIgnored private var lastProgressSave = Date.distantPast
    @ObservationIgnored private var didStart = false
    @ObservationIgnored private var didLoadSavedSubtitles = false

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
        if let saved = LibraryStore.shared.progress[request.file.id], !saved.isWatched, saved.position > 30 {
            media.addOption(":start-time=\(Int(saved.position - 5))")
        }
        player.media = media
        player.delegate = self
    }

    func attach(to view: UIView) {
        player.drawable = view
        if !didStart {
            didStart = true
            // La sesión de audio debe estar activa; si no, iOS puede silenciar la salida de VLC.
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
            try? session.setActive(true)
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
    }

    func selectSubtitle(_ index: Int32) {
        player.currentVideoSubTitleIndex = index
        currentSubtitle = index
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

    /// Alterna entre ajustar (barras negras) y rellenar la pantalla recortando.
    func toggleFill(viewSize: CGSize) {
        fillScreen.toggle()
        if fillScreen, viewSize.width > 0, viewSize.height > 0 {
            let ratio = "\(Int(viewSize.width)):\(Int(viewSize.height))"
            ratio.withCString { player.videoCropGeometry = strdup($0) }
        } else {
            player.videoCropGeometry = nil
        }
    }

    /// Añade un fichero de subtítulos externo (.srt) y, si `select`, lo activa.
    func addSubtitle(_ url: URL, select: Bool) {
        player.addPlaybackSlave(url, type: .subtitle, enforce: select)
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
            player.addPlaybackSlave(url, type: .subtitle, enforce: sub.id == selectedID)
        }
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
        let subs = tracks(player.videoSubTitlesNames, player.videoSubTitlesIndexes)
        if audio != audioTracks { audioTracks = audio }
        if subs != subtitleTracks { subtitleTracks = subs }
        if currentAudio != player.currentAudioTrackIndex { currentAudio = player.currentAudioTrackIndex }
        if currentSubtitle != player.currentVideoSubTitleIndex { currentSubtitle = player.currentVideoSubTitleIndex }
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
            loadSavedSubtitles()
            refreshTracks()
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
        if audioTracks.isEmpty { refreshTracks() }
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

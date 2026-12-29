import UIKit
import AVFoundation

/// Pantalla externa (AirPlay con «Duplicar pantalla», o un cable HDMI).
///
/// Sin esto iOS duplica el iPhone en el televisor y el vídeo se ve en los dos. Mientras hay un
/// vídeo abierto, la app pone en la pantalla externa una ventana propia con solo el vídeo
/// (VLC pinta en ella) y en el iPhone quedan los controles. Fuera del reproductor no se crea
/// ninguna ventana y iOS sigue duplicando la pantalla como siempre.
@MainActor @Observable
final class ExternalDisplay {
    static let shared = ExternalDisplay()

    /// Escena de la pantalla externa conectada (nil = no hay ninguna).
    @ObservationIgnored private var scene: UIWindowScene?
    @ObservationIgnored private var window: UIWindow?
    /// Vista en la que pinta VLC cuando el vídeo va a la pantalla externa.
    @ObservationIgnored private(set) var videoView: UIView?

    /// Hay una pantalla externa conectada.
    private(set) var isConnected = false
    /// El vídeo se está mostrando en la pantalla externa.
    private(set) var isPresenting = false

    /// Nombre del dispositivo AirPlay (p. ej. «Salón»), si iOS lo da.
    var deviceName: String? {
        AVAudioSession.sharedInstance().currentRoute.outputs
            .first { $0.portType == .airPlay || $0.portType == .HDMI }?.portName
    }

    init() {
        // Además del delegado de escena, por los avisos del sistema: así se detecta aunque iOS
        // haya entregado la escena a otro delegado
        let center = NotificationCenter.default
        center.addObserver(forName: UIScene.willConnectNotification, object: nil, queue: .main) { note in
            guard let scene = note.object as? UIWindowScene else { return }
            MainActor.assumeIsolated { ExternalDisplay.shared.connect(scene) }
        }
        center.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { note in
            guard let scene = note.object as? UIScene else { return }
            MainActor.assumeIsolated { ExternalDisplay.shared.disconnect(scene) }
        }
        refresh()
    }

    /// Busca entre las escenas abiertas la de una pantalla externa (por si se conectó antes).
    func refresh() {
        if scene == nil, let found = UIApplication.shared.connectedScenes
            .first(where: { $0.session.role == .windowExternalDisplayNonInteractive }) as? UIWindowScene {
            connect(found)
        }
    }

    func connect(_ scene: UIWindowScene) {
        guard scene.session.role == .windowExternalDisplayNonInteractive else { return }
        self.scene = scene
        isConnected = true
    }

    func disconnect(_ scene: UIScene) {
        guard scene === self.scene else { return }
        endPresenting()
        self.scene = nil
        isConnected = false
    }

    /// Crea la ventana del vídeo en la pantalla externa y devuelve la vista donde debe pintar VLC.
    func beginPresenting() -> UIView? {
        guard let scene else { return nil }
        if let videoView { return videoView }
        let controller = UIViewController()
        controller.view.backgroundColor = .black
        let video = UIView(frame: controller.view.bounds)
        video.backgroundColor = .black
        video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(video)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
        videoView = video
        isPresenting = true
        return video
    }

    /// Quita la ventana: la pantalla externa vuelve a duplicar el iPhone.
    func endPresenting() {
        window?.isHidden = true
        window = nil
        videoView = nil
        isPresenting = false
    }
}

/// Recibe la escena que iOS crea para la pantalla externa.
final class ExternalSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        MainActor.assumeIsolated { ExternalDisplay.shared.connect(scene) }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        MainActor.assumeIsolated { ExternalDisplay.shared.disconnect(scene) }
    }
}

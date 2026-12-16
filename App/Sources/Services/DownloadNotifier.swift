import Foundation
import UserNotifications

/// Notificaciones locales al terminar o fallar una descarga. Funcionan también con la app en
/// segundo plano: iOS la despierta cuando termina la sesión de descargas y ahí se avisa.
enum DownloadNotifier {
    /// Identificador de las notificaciones de descargas (al tocarlas se abre la pestaña Descargas).
    static let category = "download"

    /// Pide permiso la primera vez que se descarga algo (iOS solo lo pregunta una vez).
    static func requestAuthorizationIfNeeded() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    /// `interrupted`: la descarga se cortó pero se puede reanudar desde donde iba.
    static func notify(title: String, subtitle: String?, error: String?, interrupted: Bool = false) {
        let content = UNMutableNotificationContent()
        let name = title + (subtitle.map { " · \($0)" } ?? "")
        if let error, interrupted {
            content.title = "Descarga interrumpida"
            content.body = "\(name): \(error). Puedes reanudarla desde Descargas."
        } else if let error {
            content.title = "La descarga ha fallado"
            content.body = "\(name): \(error)"
        } else {
            content.title = "Descarga terminada"
            content.body = "\(name) ya se puede ver sin conexión"
        }
        content.sound = .default
        content.categoryIdentifier = category
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

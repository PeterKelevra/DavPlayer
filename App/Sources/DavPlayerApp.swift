import SwiftUI
import AVFoundation
import UserNotifications

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    /// Con la app abierta, el aviso de la descarga también se muestra como banner.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    /// Al tocar el aviso de una descarga se abre la pestaña Descargas.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.notification.request.content.categoryIdentifier == DownloadNotifier.category {
            Task { @MainActor in DownloadManager.shared.openDownloadsRequested = true }
        }
        completionHandler()
    }

    /// iOS despierta la app cuando terminan descargas en segundo plano.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        DownloadManager.shared.backgroundCompletionHandler = completionHandler
    }
}

@main
struct DavPlayerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var library = LibraryStore.shared
    @State private var downloads = DownloadManager.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(library)
                .environment(downloads)
                .preferredColorScheme(.dark)
                .task { await library.refreshIfStale() }
        }
    }
}

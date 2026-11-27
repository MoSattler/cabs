import CabsKit
import SwiftUI
import UIKit

@main
struct CabsApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup {
            RootView(app: delegate.app)
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    let app = AppModel(store: KeychainCredentialStore(), storage: .device)

    /// Runs for every launch, also when iOS starts the app in the background (to hand over
    /// finished downloads): the session, and with it the download manager, must exist then too.
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Covers are cached by URL (see APIClient.cover); the default disk cache is too small for a library.
        URLCache.shared = URLCache(memoryCapacity: 32_000_000, diskCapacity: 300_000_000)
        Task { await app.restore() }
        return true
    }

    /// Downloads run in a background URLSession; iOS wants to hear when their events have been handled.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        DownloadManager.backgroundEventsCompletion = completionHandler
    }
}

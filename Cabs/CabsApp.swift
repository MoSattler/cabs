import CabsKit
import SwiftUI
import UIKit

@main
struct CabsApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var app = AppModel(store: KeychainCredentialStore())

    init() {
        // Covers are cached by URL (see APIClient.cover); the default disk cache is too small for a library.
        URLCache.shared = URLCache(memoryCapacity: 32_000_000, diskCapacity: 300_000_000)
    }

    var body: some Scene {
        WindowGroup {
            RootView(app: app)
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Downloads run in a background URLSession; iOS wakes the app when they finish and wants
    /// to hear when their events have been handled.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        DownloadManager.backgroundEventsCompletion = completionHandler
    }
}

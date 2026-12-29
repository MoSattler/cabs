import CabsKit
import SwiftUI

@main
struct CabsApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        MacScenes(app: delegate.app)
    }
    #else
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup {
            RootView(app: delegate.app)
        }
    }
    #endif
}

#if os(macOS)
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let app = AppModel(store: KeychainCredentialStore(), storage: .device)

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { await app.restore() }
    }

    /// Cabs goes on playing from the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Quits once the server knows where playback stopped and what is in the Queue, or after three
    /// seconds if it doesn't answer.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await app.stopPlayback()
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task {
            try? await Task.sleep(for: .seconds(3))
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
#else
final class AppDelegate: NSObject, UIApplicationDelegate {
    let app = AppModel(store: KeychainCredentialStore(), storage: .device)

    /// Runs for every launch, also when iOS starts the app in the background (to hand over
    /// finished downloads): the session, and with it the download manager, must exist then too.
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        Task { await app.restore() }
        return true
    }

    /// Downloads run in a background URLSession; iOS wants to hear when their events have been handled.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        DownloadManager.backgroundEventsCompletion = completionHandler
    }
}
#endif

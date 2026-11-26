import CabsKit
import SwiftUI

@main
struct CabsApp: App {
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

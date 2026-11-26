import CabsKit
import SwiftUI

@main
struct CabsApp: App {
    @State private var app = AppModel(store: KeychainCredentialStore())

    var body: some Scene {
        WindowGroup {
            RootView(app: app)
        }
    }
}

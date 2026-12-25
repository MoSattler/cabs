#if os(macOS)
import SwiftUI

/// The Mac app: its window, the player in the menu bar, and Settings.
public struct MacScenes: Scene {
    static let windowID = "cabs"

    private let app: AppModel
    @AppStorage(Preferences.showsInMenuBarKey) private var showsInMenuBar = true

    public init(app: AppModel) {
        self.app = app
    }

    public var body: some Scene {
        Window("Cabs", id: Self.windowID) {
            RootView(app: app)
                .frame(minWidth: 380, minHeight: 560)
        }
        .defaultSize(width: 460, height: 760)

        MenuBarExtra(isInserted: $showsInMenuBar) {
            MenuBarPlayer(app: app)
        } label: {
            if let mark = Self.mark { Image(nsImage: mark) } else { Text("Cabs") }
        }
        .menuBarExtraStyle(.window)

        Settings {
            Form {
                Toggle("Show Cabs in the menu bar", isOn: $showsInMenuBar)
            }
            .padding(20)
            .frame(width: 360)
        }
    }

    /// The Cabs mark as the menu bar wants it: a template, which macOS colours for a light or dark bar.
    @MainActor private static let mark: NSImage? = {
        let renderer = ImageRenderer(content: BrandMark())
        renderer.proposedSize = ProposedViewSize(width: 18, height: 18)
        renderer.scale = 2
        let image = renderer.nsImage
        image?.isTemplate = true
        image?.accessibilityDescription = "Cabs"
        return image
    }()
}
#endif

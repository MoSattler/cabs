import SwiftUI

extension View {
    /// Runs `action` whenever the app comes to the front.
    func onComingToFront(perform action: @escaping () async -> Void) -> some View {
        modifier(ComingToFront(action: action))
    }
}

/// On the Mac the scene's phase only tells whether its window can be seen, and a window can be
/// seen while another app is in use. There the app itself says when it is the one in use again.
private struct ComingToFront: ViewModifier {
    let action: () async -> Void
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await action() } }
            }
            #if os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                // Not to be seen yet, its phase is about to change.
                if scenePhase == .active { Task { await action() } }
            }
            #endif
    }
}

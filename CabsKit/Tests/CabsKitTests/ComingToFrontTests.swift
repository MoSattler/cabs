#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import CabsKit

@MainActor @Suite struct ComingToFrontTests {
    private struct Screen: View {
        let phase: ScenePhase
        let action: () -> Void

        var body: some View {
            Color.clear
                .onComingToFront { action() }
                .environment(\.scenePhase, phase)
        }
    }

    /// A click into the window from another app doesn't change the scene's phase. A hidden app
    /// brought back changes both, and counts once.
    @Test func everyReturnToTheMacAppCountsOnce() async throws {
        var returns = 0
        let host = NSHostingView(rootView: Screen(phase: .active) { returns += 1 })
        func show(_ phase: ScenePhase) async throws {
            host.rootView = Screen(phase: phase) { returns += 1 }
            try await settle()
        }
        func useAgain() async throws {
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            try await settle()
        }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        try await settle()
        #expect(returns == 0)

        try await useAgain()
        #expect(returns == 1)

        try await show(.background)
        try await useAgain()
        #expect(returns == 1)
        try await show(.active)
        #expect(returns == 2)
    }
}
#endif

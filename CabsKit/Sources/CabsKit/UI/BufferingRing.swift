import SwiftUI

/// A turning ring around a play button while the audio is still on its way, as in Castro.
///
/// AVPlayer waits a moment at every start and seek, even in a download (about 0.15 s on a
/// Mac), so the ring shows only once a wait has lasted half a second.
struct BufferingRing: View {
    let lineWidth: CGFloat
    @State private var isShown = false
    @State private var isTurning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.3)
            .stroke(Theme.accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(isTurning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: isTurning)
            .opacity(isShown ? 1 : 0)
            .task {
                guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return } // gone sooner
                isShown = true
                isTurning = true
            }
            .accessibilityHidden(true)
    }
}

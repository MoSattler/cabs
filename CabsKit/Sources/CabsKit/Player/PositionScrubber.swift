import SwiftUI

/// Scrubs over the whole book or episode, as in Castro: time heard on the left, time left
/// on the right.
struct PositionScrubber: View {
    let timeline: Timeline
    /// Kept by the screen, which shows the chapter and cover of the time scrubbed to.
    @Binding var scrub: Scrubbing

    @Environment(Player.self) private var player

    var body: some View {
        let time = scrub.time ?? player.currentTime
        let length = max(timeline.duration, 1)
        VStack(spacing: 6) {
            Slider(
                value: Binding(get: { min(max(time, 0), length) }, set: { go(to: scrub.changed(to: $0, playerAt: player.currentTime)) }),
                in: 0...length
            )
            .tint(Theme.accent)
            .accessibilityLabel("Position")
            .accessibilityAdjustableAction { direction in
                // VoiceOver's swipe up/down: skip like the buttons do, instead of scrubbing.
                Task { await player.skip(by: direction == .increment ? player.skipForwardSeconds : -player.skipBackSeconds) }
            }
            .accessibilityValue("\(Format.clock(time)) of \(Format.clock(timeline.duration))")
            HStack {
                Text(Format.clock(time))
                Spacer()
                Text("−" + Format.clock(max(timeline.duration - time, 0)))
            }
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(Theme.secondary)
            .accessibilityHidden(true)
        }
    }

    /// Sends the player where the scrubber says, if it says anywhere, and on to wherever the
    /// scrubber has moved meanwhile. The whole run is one move, and ends with what it was in.
    private func go(to target: Double?) {
        guard let target, let key = player.currentKey else { return }
        Task {
            await player.scrub(to: target)
            guard player.currentKey == key else {
                scrub = Scrubbing()
                return
            }
            let start = scrub.start
            if let next = scrub.arrived(at: target) {
                go(to: next)
            } else if let start {
                player.finishMove(from: start)
            }
        }
    }
}

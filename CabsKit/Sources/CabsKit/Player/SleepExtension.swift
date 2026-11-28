import AVFoundation

/// Castro's "Sleep timer extended": when the sleep timer has stopped playback and Play is
/// pressed soon after, the listener is still awake, so the same timer starts again.
struct SleepExtension: Equatable {
    enum Kind: Equatable { case minutes(Int), endOfChapter }

    /// How long after the timer stopped playback Play still extends it. Later than that it is
    /// another listening session, and nobody asked for a timer in it.
    static let window: TimeInterval = 10 * 60

    private var stopped: Kind?
    private var stoppedAt = Date.distantPast

    /// The sleep timer has just paused playback.
    mutating func timerStopped(_ kind: Kind, at now: Date = Date()) {
        stopped = kind
        stoppedAt = now
    }

    /// Something else was loaded or a timer was chosen: nothing to extend any more.
    mutating func forget() {
        stopped = nil
    }

    /// Play was pressed. Returns the timer to start again, if the last one ran out just before.
    mutating func playPressed(at now: Date = Date()) -> Kind? {
        defer { stopped = nil }
        return now.timeIntervalSince(stoppedAt) <= Self.window ? stopped : nil
    }
}

#if os(iOS)
/// Says a short sentence through the app's audio, and returns when it has been said.
@MainActor
final class Announcer: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var finished: CheckedContinuation<Void, Never>?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func say(_ text: String) async {
        finish()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US") // the sentences are English
        await withCheckedContinuation { continuation in
            finished = continuation
            synthesizer.speak(utterance)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in finish() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in finish() }
    }

    private func finish() {
        finished?.resume()
        finished = nil
    }
}
#endif

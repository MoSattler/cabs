/// What the scrubber shows while the player catches up with it, and where the player goes next.
///
/// Every value the slider reports is a place to go, during a drag and while the thumb glides on
/// after it. The slider's word that a drag ended can't be waited for: on iOS 27 SwiftUI's
/// `Slider` sometimes never calls `onEditingChanged(false)` after a quick flick, and from then
/// on not at all, while its values keep coming (docs/UPSTREAM.md, C). One seek runs at a
/// time; values that arrive meanwhile are merged into the latest, which goes next. The latest
/// value is shown until the player has got there.
struct Scrubbing: Equatable {
    /// The time to show in place of the player's; nil shows the player's.
    private(set) var time: Double?
    /// Where the player was when this run of seeks began, for the log.
    private(set) var start: Double?

    /// The slider's value changed while the player was at `now`. Returns where the player
    /// should go now, or nil while an earlier seek is still on its way.
    mutating func changed(to value: Double, playerAt now: Double) -> Double? {
        defer { time = value }
        guard start == nil else { return nil }
        start = now
        return value
    }

    /// The player has gone to `target`. Returns where it should go next, if the slider moved on
    /// meanwhile; nil hands the display back to the player.
    mutating func arrived(at target: Double) -> Double? {
        if let time, time != target { return time }
        time = nil
        start = nil
        return nil
    }
}

/// What the scrubber shows while the player catches up with it.
///
/// A slider keeps moving its thumb for a moment after the finger lifts, so values still arrive
/// once it has said that editing ended. Each value that is sent to the player is shown until the
/// player has got there, and only the latest one hands the display back to the player.
struct Scrubbing: Equatable {
    /// The time to show in place of the player's; nil shows the player's.
    private(set) var time: Double?
    private(set) var isEditing = false

    /// The slider's value changed. Returns where the player should go now, if anywhere: while
    /// the finger is down nothing is sent.
    mutating func changed(to value: Double) -> Double? {
        time = value
        return isEditing ? nil : value
    }

    /// The finger went down or lifted. Returns where the player should go now, if anywhere.
    mutating func editing(_ editing: Bool) -> Double? {
        isEditing = editing
        return editing ? nil : time
    }

    /// The player has gone to `target`.
    mutating func arrived(at target: Double) {
        if time == target, !isEditing { time = nil }
    }
}

import Foundation

/// A book's time is one line from 0 to `duration`, even when it is split over several files.
/// This maps that time to a file and an offset in it, and finds chapters on it.
struct Timeline: Sendable {
    let tracks: [AudioTrack]
    let chapters: [Chapter]
    let duration: Double

    init(tracks: [AudioTrack], chapters: [Chapter], duration: Double) {
        self.tracks = tracks.sorted { $0.startOffset < $1.startOffset }
        self.chapters = chapters.sorted { $0.start < $1.start }
        self.duration = duration
    }

    /// The track that plays at `time` (as a position in `tracks`) and how far into it.
    func locate(_ time: Double) -> (track: Int, offset: Double) {
        let time = clamp(time)
        let position = tracks.lastIndex { $0.startOffset <= time } ?? 0
        return (position, time - tracks[position].startOffset)
    }

    func clamp(_ time: Double) -> Double {
        min(max(time, 0), duration)
    }

    func chapter(at time: Double) -> Chapter? {
        chapters.last { $0.start <= time }
    }

    func chapterNumber(at time: Double) -> Int? {
        chapters.lastIndex { $0.start <= time }.map { $0 + 1 }
    }

    /// Start of the next chapter, or nil in the last one.
    func nextChapterStart(after time: Double) -> Double? {
        chapters.first { $0.start > time + 0.5 }?.start
    }

    /// Like a CD player: the start of this chapter, or of the previous one if this one
    /// started less than 3 seconds ago.
    func previousChapterStart(before time: Double) -> Double {
        guard let index = chapters.lastIndex(where: { $0.start <= time }) else { return 0 }
        if time - chapters[index].start < 3, index > 0 { return chapters[index - 1].start }
        return chapters[index].start
    }
}

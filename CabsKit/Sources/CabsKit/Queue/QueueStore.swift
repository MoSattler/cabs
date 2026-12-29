import Foundation
import Observation

/// A book or an episode, as the Queue and the Inbox hold it.
public struct MediaEntry: Codable, Sendable, Hashable, Identifiable {
    public let item: LibraryItem
    public let episode: Episode?

    public var id: ProgressKey { ProgressKey(itemID: item.id, episodeID: episode?.id) }
    var title: String { episode?.title ?? item.title }
    /// The show for an episode, the author for a book.
    var subtitle: String? { episode == nil ? item.author : item.title }
    var duration: Double? { episode?.length ?? item.media.duration }

    /// Seconds left from where listening picks up (`ProgressOutbox.startPosition`): all of it for
    /// something not started, or heard to the end. nil when its length isn't known.
    func remaining(from position: Double?) -> Double? {
        duration.map { max($0 - (position ?? 0), 0) }
    }
    /// Where it comes from, next to its length: an episode's date ("Yesterday"), a book's author.
    var origin: String? { episode.map { $0.publishedDate.map { Format.relativeDay($0) } } ?? subtitle }

    init(item: LibraryItem, episode: Episode?) {
        self.item = item.withoutContents
        self.episode = episode
    }
}

/// A book or an episode as the server has it now: its entry, and its chapters.
struct MediaDetails: Sendable, Equatable {
    let entry: MediaEntry
    private let chapters: [Chapter]
    private let fileLengths: [Double]

    init(item: LibraryItem, episode: Episode?) {
        entry = MediaEntry(item: item, episode: episode)
        chapters = (episode == nil ? item.media.chapters : episode?.chapters) ?? []
        fileLengths = episode.map { [$0.length].compactMap(\.self) } ?? item.media.tracks?.map(\.duration) ?? []
    }

    /// The chapters for a copy whose files are this long, in order. They are times in the files,
    /// so a copy of files that were replaced on the server since keeps its own: nil.
    func chapters(forFiles lengths: [Double]) -> [Chapter]? {
        lengths == fileLengths ? chapters : nil
    }
}

/// The ordered list of what plays next. The first entry is what's playing (or plays next).
/// It is the same on every device of the account: `Session.syncQueue` brings it together with the
/// one on the server (`ServerQueue`). Stored on this device too, one file per account, so it is
/// there and can be changed without a connection.
@MainActor
@Observable
public final class QueueStore {
    public enum Position { case next, last }

    public private(set) var entries: [MediaEntry] = []
    /// The server's Queue as this device last read or wrote it; nil before the first sync. What
    /// `entries` has differently still has to be sent.
    private(set) var synced: [ProgressKey]?
    /// The playlist with each library's part of the Queue, by library, as far as it is known.
    private(set) var playlists: [String: String] = [:]
    /// Called after every change made here (the session keeps the Queue's entries downloaded, and
    /// tells the server).
    @ObservationIgnored var onChange: (() -> Void)?
    private let fileURL: URL?

    private struct Stored: Codable {
        var entries: [MediaEntry]
        var synced: [ProgressKey]?
        var playlists: [String: String]
    }

    /// `fileURL` nil keeps the queue in memory only (tests, previews).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        if let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            (entries, synced, playlists) = (stored.entries, stored.synced, stored.playlists)
        } else {
            // Up to 1.10.5 the file was the entries alone.
            entries = (try? JSONDecoder().decode([MediaEntry].self, from: data)) ?? []
        }
    }

    public func contains(_ item: LibraryItem, episode: Episode? = nil) -> Bool {
        contains(ProgressKey(itemID: item.id, episodeID: episode?.id))
    }

    func contains(_ id: ProgressKey) -> Bool {
        entries.contains { $0.id == id }
    }

    /// Adds an entry, moving it if it's already queued. `next` goes right after `playing`
    /// (the entry loaded in the player), or to the top when nothing is loaded.
    public func add(_ item: LibraryItem, episode: Episode? = nil, at position: Position, playing: ProgressKey? = nil) {
        let entry = MediaEntry(item: item, episode: episode)
        entries.removeAll { $0.id == entry.id }
        switch position {
        case .last:
            entries.append(entry)
        case .next:
            let afterPlaying = playing != nil && entries.first?.id == playing
            entries.insert(entry, at: afterPlaying ? 1 : 0)
        }
        save()
    }

    /// Playing something from anywhere puts it at the top.
    func moveToTop(_ item: LibraryItem, episode: Episode?) {
        add(item, episode: episode, at: .next)
    }

    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        entries.move(fromOffsets: source, toOffset: destination)
        save()
    }

    public func remove(_ id: ProgressKey) {
        entries.removeAll { $0.id == id }
        save()
    }

    /// Takes over what the server now says about the entries: titles, covers.
    func update(_ details: [ProgressKey: MediaDetails]) {
        let updated = entries.map { details[$0.id]?.entry ?? $0 }
        guard updated != entries else { return }
        entries = updated
        save()
    }

    // MARK: Syncing

    /// Whether the server doesn't know yet what was changed here.
    var hasNews: Bool { entries.map(\.id) != synced }

    /// Whether it was taken off here since the server's Queue was last read or written.
    func isTakenOff(_ id: ProgressKey) -> Bool {
        synced?.contains(id) == true && !contains(id)
    }

    /// What a sync came to: the Queue, and with it the server's as it is known now. Nothing was
    /// changed here by that, so `onChange` isn't called.
    func take(_ merged: [MediaEntry], synced: [ProgressKey], playlists: [String: String]) {
        guard (merged, synced, playlists) != (entries, self.synced, self.playlists) else { return }
        if merged != entries { entries = merged }
        (self.synced, self.playlists) = (synced, playlists)
        store()
    }

    private func save() {
        onChange?()
        store()
    }

    private func store() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Stored(entries: entries, synced: synced, playlists: playlists)).write(to: fileURL, options: .atomic)
        } catch {
            // The queue still works for this launch; the next change tries again.
        }
    }
}

extension LibraryItem {
    /// The item without its chapter or episode lists, which can be large and are fetched fresh.
    var withoutContents: LibraryItem {
        let media = Media(
            metadata: media.metadata, coverPath: media.coverPath, duration: media.duration,
            numChapters: media.chapters?.count ?? media.numChapters,
            numEpisodes: nil, // in a playlist the server says 0
            chapters: nil, episodes: nil, tracks: nil
        )
        return LibraryItem(id: id, libraryId: libraryId, mediaType: mediaType, addedAt: addedAt, updatedAt: updatedAt, media: media, recentEpisode: nil)
    }
}

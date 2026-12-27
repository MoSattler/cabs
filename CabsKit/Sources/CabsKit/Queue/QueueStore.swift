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
struct MediaDetails: Sendable {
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
/// Stored on this device, one file per account: Audiobookshelf playlists belong to a single
/// library, so they can't hold books and episodes together.
@MainActor
@Observable
public final class QueueStore {
    public enum Position { case next, last }

    public private(set) var entries: [MediaEntry] = []
    /// Called after every change (the session keeps the Queue's entries downloaded).
    @ObservationIgnored var onChange: (() -> Void)?
    private let fileURL: URL?

    /// `fileURL` nil keeps the queue in memory only (tests, previews).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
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

    /// What is in progress on the server belongs in the Queue. Those not yet here go to the
    /// top in the order given, below `playing` (the entry loaded in the player) if that is first.
    func add(inProgress arrivals: [MediaEntry], playing: ProgressKey?) {
        var seen = Set(entries.map(\.id))
        let missing = arrivals.filter { seen.insert($0.id).inserted }
        guard !missing.isEmpty else { return }
        entries.insert(contentsOf: missing, at: playing != nil && entries.first?.id == playing ? 1 : 0)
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

    /// Drops entries finished or removed anywhere (another device, the web app).
    func removePutAway(_ progress: [ProgressKey: MediaProgress]) {
        let before = entries.count
        entries.removeAll { progress[$0.id]?.isPutAway == true }
        if entries.count != before { save() }
    }

    private func save() {
        onChange?()
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(entries).write(to: fileURL, options: .atomic)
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
            numEpisodes: media.episodes?.count ?? media.numEpisodes,
            chapters: nil, episodes: nil, tracks: nil
        )
        return LibraryItem(id: id, libraryId: libraryId, mediaType: mediaType, addedAt: addedAt, updatedAt: updatedAt, media: media, recentEpisode: nil)
    }
}

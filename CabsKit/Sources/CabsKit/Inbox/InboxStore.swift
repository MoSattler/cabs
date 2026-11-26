import Foundation
import Observation

/// New books and episodes waiting to be triaged: queued (next or last) or archived.
///
/// "New" means added to the server after the last check. The first check only records where
/// the server is, so an existing library doesn't flood the Inbox. Each podcast can send its new
/// episodes to the Inbox (default), straight to the end of the Queue, or nowhere (Archive).
/// Something leaves the Inbox when it's triaged, queued, or started or finished anywhere.
/// Stored on this device, one file per account.
@MainActor
@Observable
public final class InboxStore {
    public enum Route: String, Codable, CaseIterable, Sendable {
        case inbox, queue, archive
    }

    /// What the last triage did, so it can be undone.
    struct Triage {
        let entries: [(entry: MediaEntry, index: Int)]
        let queued: Bool
    }

    public private(set) var entries: [MediaEntry] = []
    private(set) var routes: [String: Route] = [:]
    private(set) var lastTriage: Triage?
    /// Server time (ms) of the newest item seen; nil until the first check.
    private var watermark: Double?
    private let fileURL: URL?

    private struct Stored: Codable {
        var watermark: Double?
        var entries: [MediaEntry]
        var routes: [String: Route]
    }

    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            watermark = stored.watermark
            entries = stored.entries
            routes = stored.routes
        }
    }

    /// Application Support/Cabs/inbox-<user id>.json
    public static func file(userID: String) -> URL {
        URL.applicationSupportDirectory
            .appending(path: "Cabs", directoryHint: .isDirectory)
            .appending(path: "inbox-\(userID).json")
    }

    // MARK: Routing

    func route(for podcastID: String) -> Route {
        routes[podcastID] ?? .inbox
    }

    func setRoute(_ route: Route, for podcastID: String) {
        routes[podcastID] = route == .inbox ? nil : route
        save()
    }

    // MARK: Detection

    /// Looks for books and episodes added since the last check (the newest 50 per library),
    /// files each one, and drops entries that were started, finished or queued meanwhile.
    func refresh(client: APIClient, queue: QueueStore) async throws {
        let libraries = try await client.libraries()
        let progress = try await client.mediaProgress()
        var arrivals: [(entry: MediaEntry, addedAt: Double)] = []
        for library in libraries {
            switch library.mediaType {
            case .book:
                for item in try await client.items(in: library.id, page: 0, limit: 50).results {
                    if let addedAt = item.addedAt { arrivals.append((MediaEntry(item: item, episode: nil), addedAt)) }
                }
            case .podcast:
                for recent in try await client.recentEpisodes(in: library.id, limit: 50) {
                    if let addedAt = recent.episode.addedAt { arrivals.append((recent.entry, addedAt)) }
                }
            }
        }
        file(arrivals, progress: progress, queue: queue)
    }

    /// The part of `refresh` that decides; separate so it can be tested without a server.
    func file(_ arrivals: [(entry: MediaEntry, addedAt: Double)], progress: [ProgressKey: MediaProgress], queue: QueueStore) {
        let newest = arrivals.map(\.addedAt).max()
        if let watermark {
            for (entry, _) in arrivals.filter({ $0.addedAt > watermark }).sorted(by: { $0.addedAt < $1.addedAt }) {
                guard progress[entry.id] == nil, !queue.contains(entry.id), !entries.contains(where: { $0.id == entry.id }) else { continue }
                switch entry.episode == nil ? .inbox : route(for: entry.item.id) {
                case .inbox: entries.insert(entry, at: 0)
                case .queue: queue.add(entry.item, episode: entry.episode, at: .last)
                case .archive: break
                }
            }
        }
        watermark = max(watermark ?? 0, newest ?? 0)
        entries.removeAll { progress[$0.id] != nil || queue.contains($0.id) }
        save()
    }

    // MARK: Triage

    func queue(_ entry: MediaEntry, at position: QueueStore.Position, in queue: QueueStore, playing: ProgressKey?) {
        queue.add(entry.item, episode: entry.episode, at: position, playing: playing)
        take([entry], queued: true)
    }

    func archive(_ entry: MediaEntry) {
        take([entry], queued: false)
    }

    func archiveAll() {
        take(entries, queued: false)
    }

    /// Puts the last triaged entries back where they were (and off the Queue if they were queued).
    func undo(in queue: QueueStore) {
        guard let lastTriage else { return }
        for (entry, index) in lastTriage.entries.sorted(by: { $0.index < $1.index }) {
            if lastTriage.queued { queue.remove(entry.id) }
            entries.insert(entry, at: min(index, entries.count))
        }
        self.lastTriage = nil
        save()
    }

    /// Played straight from the Inbox: it's in the Queue now.
    func remove(_ id: ProgressKey) {
        entries.removeAll { $0.id == id }
        save()
    }

    private func take(_ taken: [MediaEntry], queued: Bool) {
        let indexed = taken.compactMap { entry in entries.firstIndex(of: entry).map { (entry, $0) } }
        entries.removeAll { taken.contains($0) }
        lastTriage = Triage(entries: indexed, queued: queued)
        save()
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(Stored(watermark: watermark, entries: entries, routes: routes)).write(to: fileURL, options: .atomic)
        } catch {
            // Still works for this launch; the next change tries again.
        }
    }
}

/// One entry of `GET /api/libraries/:id/recent-episodes`: an episode with its show.
struct RecentEpisode: Decodable {
    let episode: Episode
    let entry: MediaEntry

    private enum CodingKeys: String, CodingKey { case libraryItemId, libraryId, updatedAt, podcast }
    private struct Podcast: Decodable {
        let metadata: LibraryItem.Metadata
        let coverPath: String?
    }

    init(from decoder: any Decoder) throws {
        episode = try Episode(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let podcast = try container.decode(Podcast.self, forKey: .podcast)
        let show = LibraryItem(
            id: try container.decode(String.self, forKey: .libraryItemId),
            libraryId: try container.decode(String.self, forKey: .libraryId),
            mediaType: .podcast,
            addedAt: nil,
            updatedAt: try container.decodeIfPresent(Double.self, forKey: .updatedAt) ?? 0,
            media: LibraryItem.Media(
                metadata: podcast.metadata, coverPath: podcast.coverPath, duration: nil,
                numChapters: nil, numEpisodes: nil, chapters: nil, episodes: nil, tracks: nil
            ),
            recentEpisode: nil
        )
        entry = MediaEntry(item: show, episode: episode)
    }
}

extension APIClient {
    /// Newest episodes first, across the library's shows.
    func recentEpisodes(in libraryID: String, limit: Int) async throws -> [RecentEpisode] {
        struct Payload: Decodable { let episodes: [RecentEpisode] }
        return try await send("api/libraries/\(libraryID)/recent-episodes", query: [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "page", value: "0"),
        ]).decode(Payload.self).episodes
    }
}

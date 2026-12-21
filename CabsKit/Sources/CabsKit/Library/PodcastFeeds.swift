import Foundation
import Observation

/// The feeds of podcasts on the server, read through it and kept for this run of the app or
/// until a podcast's page is pulled down, so the page can list what the feed has beyond what the
/// server holds. The server reads feeds for its admins only; for anyone else there is simply
/// nothing here.
@MainActor
@Observable
final class PodcastFeeds {
    /// A feed's episodes that have audio, by the podcast's id.
    private(set) var episodes: [String: [FeedEpisode]] = [:]
    private(set) var loading: Set<String> = []
    private let client: APIClient

    init(client: APIClient) {
        self.client = client
    }

    /// Reads the podcast's feed: once per run, and again when `fresh`.
    func load(for podcast: LibraryItem, fresh: Bool = false) async {
        guard let url = podcast.media.metadata.feedUrl?.nonEmpty, !loading.contains(podcast.id),
              fresh || episodes[podcast.id] == nil
        else { return }
        loading.insert(podcast.id)
        defer { loading.remove(podcast.id) }
        guard let feed = try? await client.podcastFeed(url) else { return }
        adopt(feed, for: podcast.id)
    }

    /// Takes a feed that was read already (the Search tab reads it before subscribing), so
    /// it isn't read a second time.
    func adopt(_ feed: PodcastFeed, for podcastID: String) {
        episodes[podcastID] = feed.listed.filter { $0.enclosureURL != nil }
    }
}

/// An episode as a podcast's page lists it: one the server has, or one that so far is only in
/// the feed.
enum ListedEpisode: Identifiable {
    case held(MediaEntry)
    case inFeed(FeedEpisode)

    /// The podcast's episodes, newest first: `held`, the server's, and those of `feed` that the
    /// server doesn't have.
    static func all(of podcast: LibraryItem, held: [Episode], feed: [FeedEpisode]) -> [ListedEpisode] {
        (held.map { .held(MediaEntry(item: podcast, episode: $0)) } + FeedEpisode.missing(feed, from: held).map(ListedEpisode.inFeed))
            .sorted { $0.published > $1.published }
    }

    var id: String {
        switch self {
        case .held(let entry): "held/\(entry.id.episodeID ?? entry.id.itemID)"
        case .inFeed(let episode): "feed/\(episode.key)"
        }
    }

    var title: String {
        switch self {
        case .held(let entry): entry.title
        case .inFeed(let episode): episode.title
        }
    }

    /// Seconds since 1970.
    var published: Double {
        switch self {
        case .held(let entry): (entry.episode?.publishedAt ?? 0) / 1000
        case .inFeed(let episode): episode.published?.timeIntervalSince1970 ?? 0
        }
    }
}

/// Follows what the server is downloading for a podcast, for as long as the session lasts, so
/// leaving the page doesn't matter: an episode that arrives reaches the Inbox by itself. Also
/// has the server look for new episodes now, and download an episode that so far is only in
/// the feed, and once that one is there does what was asked: plays it, or puts it in the Queue,
/// from where it comes to the device like everything queued.
///
/// The server's list of downloads can be older than the request (it answers from a cache; see
/// docs/UPSTREAM.md), so an episode missing from it says nothing. One that was asked for is
/// waited for until it is on the server, and has failed only when the list showed it and then
/// lost it without it arriving, or when it hasn't arrived within `patience`.
@MainActor
@Observable
final class EpisodeFetcher {
    enum Then: Equatable { case play, queue(QueueStore.Position) }
    enum State: Equatable { case fetching, failed(String) }

    private struct Key: Hashable {
        let podcastID: String
        let episode: String
    }

    private struct Request {
        let episode: FeedEpisode
        let then: Then
        let asked = ContinuousClock.now
        /// The server's list has shown it, so leaving the list without arriving means it failed.
        var wasListed = false
    }

    private var states: [Key: State] = [:]
    /// The episodes the server is fetching right now, as `FeedEpisode.key`, by podcast id:
    /// asked for here, or its own doing (just subscribed, or its schedule found them).
    private(set) var incoming: [String: Set<String>] = [:]
    /// Counts the times episodes arrived: a page showing their podcast reads it again.
    private(set) var arrivals = 0
    /// Called when episodes have arrived on the server: the session looks for what is new.
    @ObservationIgnored var onArrival: (() async -> Void)?
    @ObservationIgnored private var wanted: [Key: Request] = [:]
    @ObservationIgnored private var watchers: [String: Task<Void, Never>] = [:]
    /// How long to wait between two looks at the server.
    @ObservationIgnored var pause: Duration = .seconds(2)
    /// How long an episode that was asked for is waited for. Long enough for a long episode
    /// from a slow host; it bounds the looks at the server when a download failed unseen.
    @ObservationIgnored var patience: Duration = .seconds(600)
    private let client: APIClient
    private let player: Player

    init(client: APIClient, player: Player) {
        self.client = client
        self.player = player
    }

    func state(of episode: FeedEpisode, in podcastID: String) -> State? {
        states[Key(podcastID: podcastID, episode: episode.key)]
            ?? (incoming[podcastID]?.contains(episode.key) == true ? .fetching : nil)
    }

    /// Asks the server for the episode and waits for it. Returns when it is there and dealt
    /// with, or has failed.
    func fetch(_ episode: FeedEpisode, of podcast: LibraryItem, then: Then) async {
        let key = Key(podcastID: podcast.id, episode: episode.key)
        guard states[key] != .fetching else { return }
        states[key] = .fetching
        do {
            try await client.downloadEpisodes([episode.json], of: podcast.id)
        } catch {
            states[key] = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return
        }
        wanted[key] = Request(episode: episode, then: then)
        follow(podcast)
        await watchers[podcast.id]?.value
    }

    /// Has the server look for new episodes in the podcast's feed now rather than at its next
    /// scheduled look, and download as many as that look would. Follows what it downloads.
    /// Returns false when the server didn't look: it lets only its admins ask.
    func checkForNew(_ podcast: LibraryItem) async -> Bool {
        let limit = PodcastServerSettings(of: podcast).maxNewEpisodesToDownload
        guard (try? await client.checkNewEpisodes(of: podcast.id, limit: limit)) != nil else { return false }
        follow(podcast)
        return true
    }

    /// Watches the podcast's downloads on the server until there are none left. One watcher
    /// per podcast; it belongs to the session, not to the page that started it.
    func follow(_ podcast: LibraryItem) {
        guard watchers[podcast.id] == nil else { return }
        watchers[podcast.id] = Task { await watch(podcast) }
    }

    private func watch(_ podcast: LibraryItem) async {
        defer {
            watchers[podcast.id] = nil
            incoming[podcast.id] = nil
        }
        var unreachable = 0
        while true {
            let listed = (try? await client.episodeDownloads(of: podcast)).map(Set.init)
            unreachable = listed == nil ? unreachable + 1 : 0
            let before = incoming[podcast.id] ?? []
            let busy = listed ?? before
            if busy != before { incoming[podcast.id] = busy.isEmpty ? nil : busy }
            // Gone from the server's list: downloaded (or given up on).
            var arrived = !before.subtracting(busy).isEmpty
            if wants(podcast.id), let held = try? await client.item(podcast.id) {
                let delivered = await settle(held, listed: listed)
                arrived = arrived || delivered
            }
            if arrived {
                arrivals += 1
                await onArrival?()
            }
            if unreachable >= 30 {
                giveUp(on: podcast.id, saying: "Couldn't reach your server to see whether the episode arrived.")
                return
            }
            guard wants(podcast.id) || !busy.isEmpty else { return }
            try? await Task.sleep(for: pause)
        }
    }

    /// The podcast has left the server: nothing asked of it will arrive.
    func forget(_ podcastID: String) {
        for key in wanted.keys where key.podcastID == podcastID {
            wanted[key] = nil
            states[key] = nil
        }
    }

    private func wants(_ podcastID: String) -> Bool {
        wanted.keys.contains { $0.podcastID == podcastID }
    }

    /// Plays or queues the wanted episodes the server now has, and gives up on those that won't
    /// come. `listed` is what the server's list of downloads says (nil: it couldn't be asked).
    /// Returns whether any arrived.
    private func settle(_ podcast: LibraryItem, listed: Set<String>?) async -> Bool {
        let held = podcast.media.episodes ?? []
        var delivered = false
        for (key, request) in wanted where key.podcastID == podcast.id {
            let isListed = listed?.contains(key.episode)
            if let episode = request.episode.match(in: held) {
                wanted[key] = nil
                states[key] = nil
                delivered = true
                switch request.then {
                case .play: await player.play(podcast, episode: episode)
                case .queue(let position): player.enqueue(MediaEntry(item: podcast, episode: episode), at: position)
                }
            } else if request.wasListed, isListed == false {
                fail(key, "Your server couldn't download this episode.")
            } else if request.asked.duration(to: .now) > patience {
                fail(key, "Your server hasn't fetched this episode yet.")
            } else if isListed == true {
                wanted[key]?.wasListed = true
            }
        }
        return delivered
    }

    private func giveUp(on podcastID: String, saying message: String) {
        for key in wanted.keys where key.podcastID == podcastID {
            fail(key, message)
        }
    }

    private func fail(_ key: Key, _ message: String) {
        wanted[key] = nil
        states[key] = .failed(message)
    }
}

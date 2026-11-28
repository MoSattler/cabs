import Foundation
import Observation

/// The feeds of podcasts on the server, read through it and kept for this run of the app, so
/// a podcast's page can list what the feed has beyond what the server holds. The server reads
/// feeds for its admins only; for anyone else there is simply nothing here.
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

/// Has the server download an episode that so far is only in the feed, and once it is there
/// does what was asked: plays it, or puts it in the Queue, from where it comes to the device
/// like everything queued. Lives as long as the session, so leaving the page doesn't matter.
@MainActor
@Observable
final class EpisodeFetcher {
    enum Then: Equatable { case play, queue(QueueStore.Position) }
    enum State: Equatable { case fetching, failed(String) }

    private struct Key: Hashable {
        let podcastID: String
        let episode: String
    }

    private var states: [Key: State] = [:]
    /// Counts the episodes that arrived: a page showing their podcast reads it again.
    private(set) var arrivals = 0
    @ObservationIgnored private var wanted: [Key: (episode: FeedEpisode, then: Then)] = [:]
    @ObservationIgnored private var watching: Set<String> = []
    /// How long to wait between two looks at the server.
    @ObservationIgnored var pause: Duration = .seconds(2)
    private let client: APIClient
    private let player: Player

    init(client: APIClient, player: Player) {
        self.client = client
        self.player = player
    }

    func state(of episode: FeedEpisode, in podcastID: String) -> State? {
        states[Key(podcastID: podcastID, episode: episode.key)]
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
        wanted[key] = (episode, then)
        await watch(podcast)
    }

    /// One watcher per podcast, for as long as something of it is on its way.
    private func watch(_ podcast: LibraryItem) async {
        guard watching.insert(podcast.id).inserted else { return }
        defer { watching.remove(podcast.id) }
        var looks = 0, unreachable = 0
        while wanted.keys.contains(where: { $0.podcastID == podcast.id }) {
            let busy = (try? await client.episodeDownloads(of: podcast))?.count
            unreachable = busy == nil ? unreachable + 1 : 0
            if let held = try? await client.item(podcast.id) {
                // The first look may come before the server has put the download on its list.
                await settle(held, serverIsDone: busy == 0 && looks > 0)
            }
            if unreachable >= 30 { giveUp(on: podcast.id, saying: "Couldn't reach your server to see whether the episode arrived.") }
            looks += 1
            if wanted.keys.contains(where: { $0.podcastID == podcast.id }) { try? await Task.sleep(for: pause) }
        }
    }

    private func settle(_ podcast: LibraryItem, serverIsDone: Bool) async {
        let held = podcast.media.episodes ?? []
        for (key, want) in wanted where key.podcastID == podcast.id {
            if let episode = want.episode.match(in: held) {
                wanted[key] = nil
                states[key] = nil
                arrivals += 1
                switch want.then {
                case .play: await player.play(podcast, episode: episode)
                case .queue(let position): player.enqueue(MediaEntry(item: podcast, episode: episode), at: position)
                }
            } else if serverIsDone {
                wanted[key] = nil
                states[key] = .failed("Your server couldn't download this episode.")
            }
        }
    }

    private func giveUp(on podcastID: String, saying message: String) {
        for key in wanted.keys where key.podcastID == podcastID {
            wanted[key] = nil
            states[key] = .failed(message)
        }
    }
}

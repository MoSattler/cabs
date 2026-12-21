import Foundation

/// Keeps a serial podcast going in the Queue. Once one of its episodes is finished there, heard
/// to its end or marked as played, the episode after it goes to the end of the Queue: the next
/// one on the podcast's page, oldest first, the feed's included. Only that one, and only if it
/// is neither finished nor queued already. One the server doesn't have yet it fetches first.
@MainActor
final class NextInSerial {
    private let client: APIClient
    private let player: Player
    private let feeds: PodcastFeeds
    private let fetcher: EpisodeFetcher
    private let account: AbilityStore

    init(client: APIClient, player: Player, feeds: PodcastFeeds, fetcher: EpisodeFetcher, account: AbilityStore) {
        self.client = client
        self.player = player
        self.feeds = feeds
        self.fetcher = fetcher
        self.account = account
    }

    /// `finished` was just finished in the Queue.
    func queue(after finished: ProgressKey) async {
        guard finished.episodeID != nil, let podcast = try? await client.item(finished.itemID), podcast.isSerial else { return }
        await feeds.load(for: podcast)
        let feed = feeds.episodes[podcast.id]
        // An admin's page lists the feed too: unread, it leaves the next one unknown.
        if feed == nil, account.abilities.isAdmin, podcast.media.metadata.feedUrl?.nonEmpty != nil { return }
        let oldestFirst = Array(ListedEpisode.all(of: podcast, held: podcast.media.episodes ?? [], feed: feed ?? []).reversed())
        guard let position = oldestFirst.firstIndex(where: { if case .held(let entry) = $0 { entry.id == finished } else { false } }),
              position + 1 < oldestFirst.count
        else { return }
        switch oldestFirst[position + 1] {
        case .held(let next):
            guard !player.queue.contains(next.id), let progress = try? await client.mediaProgress(), progress[next.id]?.isFinished != true else { return }
            player.enqueue(next, at: .last)
        case .inFeed(let next):
            await fetcher.fetch(next, of: podcast, then: .queue(.last))
        }
    }
}

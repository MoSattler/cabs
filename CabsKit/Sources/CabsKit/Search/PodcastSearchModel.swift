import Foundation
import Observation

/// The Search tab: finds podcasts in the directory, or by their feed's address, and adds them
/// to the server, which then follows their feeds. Adding is the server's to allow: only its
/// admins may.
@MainActor
@Observable
final class PodcastSearchModel {
    enum Adding: Equatable {
        case working
        case failed(String)
    }

    private(set) var results: [FoundPodcast] = []
    private(set) var searchedFor = ""
    private(set) var errorMessage: String?
    /// Nil until the server has said whether this account may add podcasts.
    private(set) var canAdd: Bool?
    private(set) var adding: [FoundPodcast.ID: Adding] = [:]
    /// Feeds read so far, by podcast. The server reads feeds for admins only.
    private(set) var feeds: [FoundPodcast.ID: PodcastFeed] = [:]
    /// The podcasts whose feed is being read, and what went wrong for those it failed for.
    private(set) var loadingFeeds: Set<FoundPodcast.ID> = []
    private(set) var feedErrors: [FoundPodcast.ID: String] = [:]
    /// The podcasts the server has, by feed and by directory id.
    private var byFeed: [String: LibraryItem] = [:]
    private var byDirectoryID: [String: LibraryItem] = [:]

    private let client: APIClient
    private let country: String

    init(client: APIClient, country: String = Locale.current.region?.identifier.lowercased() ?? "us") {
        self.client = client
        self.country = country
    }

    func isInLibrary(_ podcast: FoundPodcast) -> Bool {
        libraryItem(for: podcast) != nil
    }

    /// The server's own podcast for one the directory found, if it has it.
    func libraryItem(for podcast: FoundPodcast) -> LibraryItem? {
        podcast.itunesId.flatMap { byDirectoryID[String($0)] } ?? podcast.feedUrl.flatMap { byFeed[$0] }
    }

    /// Those removed from the server here can be added again.
    func forget(_ ids: Set<String>) {
        byFeed = byFeed.filter { !ids.contains($0.value.id) }
        byDirectoryID = byDirectoryID.filter { !ids.contains($0.value.id) }
    }

    /// What the server already has, and whether this account may add to it.
    func load() async {
        canAdd = (try? await client.abilities().isAdmin) ?? canAdd
        guard let libraries = try? await client.libraries() else { return }
        for library in libraries where library.mediaType == .podcast {
            guard let items = try? await client.allItems(in: library.id) else { continue }
            for item in items {
                if let feed = item.media.metadata.feedUrl { byFeed[feed] = item }
                if let id = item.media.metadata.itunesId { byDirectoryID[id] = item }
            }
        }
    }

    /// Results for an older query are dropped. A feed's address finds that feed's podcast.
    func search(_ query: String) async {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            results = []
            searchedFor = ""
            errorMessage = nil
            return
        }
        do {
            let found: [FoundPodcast]
            if let address = Self.feedAddress(query) {
                found = try await podcasts(inFeedAt: address)
            } else {
                found = try await client.findPodcasts(query, country: country)
            }
            try Task.checkCancellation()
            results = found
            searchedFor = query
            errorMessage = nil
        } catch {
            // Typing on stops the request for what was typed before: nothing to report.
            guard !Task.isCancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// What was typed, when it is a feed's address: http or https, as the server's web app takes one.
    static func feedAddress(_ query: String) -> String? {
        guard let url = URL(string: query), ["http", "https"].contains(url.scheme?.lowercased()),
              url.host()?.isEmpty == false
        else { return nil }
        return query
    }

    /// The podcast of the feed at `address`, read by the server; its feed is kept for the
    /// podcast's page. Nothing for a feed without a title, which can't be added.
    private func podcasts(inFeedAt address: String) async throws -> [FoundPodcast] {
        // The server reads feeds for its admins only.
        guard canAdd != false else {
            throw SearchRefusal(errorDescription: "Only an admin of this server can add a podcast by its feed's address.")
        }
        let feed: PodcastFeed
        do {
            feed = try await client.podcastFeed(address)
        } catch CabsError.server(status: 404, _) {
            // The server's answer for a feed it couldn't fetch or make sense of.
            throw SearchRefusal(errorDescription: "Your server couldn't read a podcast feed at this address.")
        }
        guard let podcast = FoundPodcast(feed: feed, address: address) else { return [] }
        feeds[podcast.id] = feed
        return [podcast]
    }

    /// The podcast's feed, for its page: its episodes and its own description. Nothing for
    /// accounts the server doesn't read feeds for.
    func loadFeed(of podcast: FoundPodcast) async {
        // Only admins get feeds read; for others the page simply has no episodes.
        guard feeds[podcast.id] == nil, !loadingFeeds.contains(podcast.id), canAdd != false, let url = podcast.feedUrl else { return }
        loadingFeeds.insert(podcast.id)
        feedErrors[podcast.id] = nil
        defer { loadingFeeds.remove(podcast.id) }
        do {
            feeds[podcast.id] = try await client.podcastFeed(url)
        } catch {
            // Leaving the page stops the request: nothing to report.
            guard !Task.isCancelled else { return }
            feedErrors[podcast.id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Adds the podcast to the server's first podcast library, has the server follow its feed,
    /// and asks for the newest episode so there is something to listen to.
    func add(_ podcast: FoundPodcast) async {
        guard adding[podcast.id] != .working, !isInLibrary(podcast) else { return }
        guard let feedURL = podcast.feedUrl, !PodcastDirectory.folderName(for: podcast.title).isEmpty else {
            adding[podcast.id] = .failed("This podcast has no feed to follow.")
            return
        }
        adding[podcast.id] = .working
        do {
            let libraries = try await client.libraries()
            guard let library = libraries.first(where: { $0.mediaType == .podcast && $0.folders?.isEmpty == false }),
                  let folder = library.folders?.first
            else {
                adding[podcast.id] = .failed("This server has no podcast library to add it to.")
                return
            }
            let feed: PodcastFeed
            if let read = feeds[podcast.id] {
                feed = read
            } else {
                feed = try await client.podcastFeed(feedURL)
                feeds[podcast.id] = feed
            }
            let item: LibraryItem
            do {
                item = try await client.addPodcast(podcast, feed: feed, to: library, folder: folder)
            } catch let CabsError.server(status: 400, reason) where reason == "Invalid podcast path" {
                // The server's words for not having been able to create the podcast's folder.
                let path = PodcastDirectory.path(for: podcast.title, in: folder)
                adding[podcast.id] = .failed("Your server couldn't create the folder “\(path)”. Audiobookshelf must be able to create folders in its podcast library's folder; check how that folder is set up on the server.")
                return
            }
            if let latest = feed.latestEpisode {
                // The podcast is added either way; the episode can be fetched on the server later.
                try? await client.downloadEpisodes([latest], of: item.id)
            }
            // Only now: the podcast's page opens on this, and finds the episode on its way.
            byFeed[feedURL] = item
            if let id = podcast.itunesId { byDirectoryID[String(id)] = item }
            adding[podcast.id] = nil
        } catch {
            adding[podcast.id] = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}

/// Why a search wasn't done, in words to show.
private struct SearchRefusal: LocalizedError {
    let errorDescription: String?
}

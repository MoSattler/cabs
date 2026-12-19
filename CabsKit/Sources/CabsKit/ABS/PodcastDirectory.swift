import Foundation

/// A podcast found in the directory, or by its feed's address. Audiobookshelf asks iTunes and
/// passes the answer on (`GET /api/search/podcast`), or reads the feed (`POST /api/podcasts/feed`),
/// so Cabs itself talks to nobody but the server.
struct FoundPodcast: Decodable, Sendable, Hashable, Identifiable {
    /// The directory's id for it; none for a podcast found by its feed's address.
    let itunesId: Int?
    let artistId: Int?
    let title: String
    let artistName: String?
    /// HTML, cleaned by the server.
    let description: String?
    let descriptionPlain: String?
    let releaseDate: String?
    let genres: [String]?
    /// Where the artwork is, on Apple's servers. Shown in the search, and given to the server
    /// when the podcast is added.
    let cover: String?
    let trackCount: Int?
    /// Missing for the few directory entries that have no feed to subscribe to.
    let feedUrl: String?
    let pageUrl: String?
    let explicit: Bool?

    /// What tells it from the others found: the directory's id, or else the feed's address.
    var id: String { itunesId.map(String.init) ?? feedUrl ?? title }

    /// The artwork Cabs shows: only the directory's, which is on Apple's servers. A feed's own
    /// picture can be anywhere, so only the server fetches it, when the podcast is added.
    var artwork: String? { itunesId == nil ? nil : cover }

    private enum CodingKeys: String, CodingKey {
        case itunesId = "id"
        case artistId, title, artistName, description, descriptionPlain, releaseDate, genres, cover, trackCount, feedUrl, pageUrl, explicit
    }

    /// "History · 400 episodes".
    var details: String {
        let genre = genres?.first { $0 != "Podcasts" }
        let count = trackCount.map { "\($0) episode\($0 == 1 ? "" : "s")" }
        return [genre, count].compactMap(\.self).joined(separator: " · ")
    }
}

extension FoundPodcast {
    /// The podcast of the feed read at `address`, made from the feed alone, as the server's web
    /// app does when an address is entered in its search. Nil for a feed without a title: the
    /// server keeps a podcast in a folder named after it.
    init?(feed: PodcastFeed, address: String) {
        let metadata = feed.metadata
        guard let title = metadata.title?.nonEmpty else { return nil }
        self.init(
            itunesId: nil, artistId: nil, title: title, artistName: metadata.author,
            description: metadata.description, descriptionPlain: metadata.descriptionPlain, releaseDate: nil,
            genres: metadata.categories, cover: metadata.image, trackCount: nil,
            // The server's: the address it read the feed at, upgraded to https if it was sent there.
            feedUrl: metadata.feedUrl?.nonEmpty ?? address, pageUrl: nil,
            explicit: ["yes", "true", "explicit"].contains(metadata.explicit?.lowercased())
        )
    }
}

/// Any JSON, kept as it came: an episode from a feed goes back to the server unchanged when
/// its download is asked for.
enum JSONValue: Codable, Sendable, Hashable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { object[key] } else { nil }
    }

    var string: String? { if case .string(let value) = self { value } else { nil } }
    var number: Double? { if case .number(let value) = self { value } else { nil } }
}

/// A podcast's feed as the server reads it (`POST /api/podcasts/feed`).
struct PodcastFeed: Decodable, Sendable, Equatable {
    struct Metadata: Decodable, Sendable, Equatable {
        let title: String?
        let author: String?
        /// The feed's picture and its categories.
        let image: String?
        let categories: [String]?
        /// The address the server read it at.
        let feedUrl: String?
        /// As the feed has it: "yes", "true", "clean"…
        let explicit: String?
        let language: String?
        let type: String?
        /// The podcast's own website.
        let link: String?
        /// The podcast in its own words: as the feed has it (HTML), and as plain text.
        let description: String?
        let descriptionPlain: String?
    }

    let metadata: Metadata
    let episodes: [JSONValue]

    /// The newest episode that has audio to fetch, by its publication time.
    var latestEpisode: JSONValue? {
        episodes.filter { $0["enclosure"]?["url"]?.string?.nonEmpty != nil }
            .max { ($0["publishedAt"]?.number ?? 0) < ($1["publishedAt"]?.number ?? 0) }
    }

    /// The episodes as a list shows them, in the feed's order.
    var listed: [FeedEpisode] {
        episodes.enumerated().compactMap { FeedEpisode($0.element, position: $0.offset) }
    }
}

/// An episode in a feed, before the server has it: what a list needs to show.
struct FeedEpisode: Identifiable, Equatable, Sendable {
    let id: Int
    let title: String
    let descriptionPlain: String?
    let published: Date?
    /// Seconds.
    let duration: Double?
    let season: String?
    let episode: String?
    /// Where its audio is, and the feed's id for it.
    let enclosureURL: String?
    let guid: String?
    /// The entry as the feed has it: it goes back to the server like this when the server is
    /// asked to download it.
    let json: JSONValue

    init?(_ json: JSONValue, position: Int) {
        guard let title = json["title"]?.string?.nonEmpty else { return nil }
        id = position
        self.json = json
        enclosureURL = json["enclosure"]?["url"]?.string?.nonEmpty
        guid = json["guid"]?.string?.nonEmpty
        self.title = title
        descriptionPlain = (json["subtitle"]?.string?.nonEmpty ?? json["descriptionPlain"]?.string?.nonEmpty)?
            .withoutShortcodes.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        published = json["publishedAt"]?.number.map { Date(timeIntervalSince1970: $0 / 1000) }
        duration = json["durationSeconds"]?.number ?? json["duration"]?.string.flatMap(Self.seconds)
        season = json["season"]?.string?.nonEmpty
        episode = json["episode"]?.string?.nonEmpty
    }

    /// Feeds write a length as seconds ("754") or as a clock ("12:34", "1:02:03").
    static func seconds(_ text: String) -> Double? {
        let parts = text.split(separator: ":").map { Double($0) }
        guard !parts.isEmpty, parts.count <= 3, parts.allSatisfy({ $0 != nil }) else { return nil }
        let total = parts.compactMap(\.self).reduce(0) { $0 * 60 + $1 }
        return total > 0 ? total : nil
    }

    /// What tells this episode from the others of its feed.
    var key: String { guid ?? enclosureURL.map(Self.clean) ?? title }

    /// An audio address without what follows "?": feeds add tracking there that changes.
    static func clean(_ url: String) -> String { String(url.prefix { $0 != "?" }) }

    /// The episodes of `listed` that are not among `held`, the server's: not the same feed id,
    /// not the same audio address, and not the same title as a file that was put there by hand.
    static func missing(_ listed: [FeedEpisode], from held: [Episode]) -> [FeedEpisode] {
        let guids = Set(held.compactMap(\.guid))
        let addresses = Set(held.compactMap { $0.enclosure?.url.map(clean) })
        let loose = Set(held.filter { $0.guid == nil && $0.enclosure?.url == nil }.map { $0.title.lowercased() })
        return listed.filter { episode in
            if let guid = episode.guid, guids.contains(guid) { return false }
            if let address = episode.enclosureURL.map(clean), addresses.contains(address) { return false }
            return !loose.contains(episode.title.lowercased())
        }
    }

    /// The server's copy of this episode among `held`, once it has one.
    func match(in held: [Episode]) -> Episode? {
        held.first { FeedEpisode.missing([self], from: [$0]).isEmpty }
    }

    /// "7m • S1E1 • 18 September 2020".
    var details: String {
        let number: String? = switch (season, episode) {
        case let (season?, episode?): "S\(season)E\(episode)"
        case let (season?, nil): "S\(season)"
        case let (nil, episode?): "E\(episode)"
        case (nil, nil): nil
        }
        return [duration.map(Format.duration), number, published.map { $0.formatted(.dateTime.day().month(.wide).year()) }]
            .compactMap(\.self).joined(separator: " • ")
    }
}

enum PodcastDirectory {
    /// The folder a podcast gets in its library: its title, made safe as a folder name the way
    /// Audiobookshelf's own web app does it (`$sanitizeFilename`).
    /// Where the server keeps a podcast of this title: its own folder in the library's.
    static func path(for title: String, in folder: Library.Folder) -> String {
        folder.fullPath + "/" + folderName(for: title)
    }

    static func folderName(for title: String) -> String {
        var name = title
        if let colon = name.firstIndex(of: ":") { name.replaceSubrange(colon...colon, with: " - ") }
        name.removeAll { #"/?<>\\:*|""#.contains($0) }
        name.unicodeScalars.removeAll { $0.value < 0x20 || (0x80...0x9F).contains($0.value) }
        name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let last = name.last, last == "." || last == " " { name.removeLast() }
        // Most file systems allow 255 bytes for a name.
        while name.utf16.count * 2 > 255 { name.removeLast() }
        return name
    }
}

/// What Audiobookshelf itself does for a podcast, as its web app's Schedule tab has it.
struct PodcastServerSettings: Encodable, Equatable {
    /// Whether the server checks the feed by itself and downloads what is new.
    var autoDownloadEpisodes: Bool
    /// When it checks: a cron expression.
    var autoDownloadSchedule: String
    /// How many new episodes it downloads per check; 0 is no limit.
    var maxNewEpisodesToDownload: Int
    /// How many episodes it keeps; 0 keeps all. Above that it deletes the oldest one each
    /// time a new one arrives.
    var maxEpisodesToKeep: Int

    /// The server's own defaults where a podcast has nothing set.
    init(of podcast: LibraryItem) {
        autoDownloadEpisodes = podcast.media.autoDownloadEpisodes ?? false
        autoDownloadSchedule = podcast.media.autoDownloadSchedule?.nonEmpty ?? "0 * * * *"
        maxNewEpisodesToDownload = podcast.media.maxNewEpisodesToDownload ?? 3
        maxEpisodesToKeep = podcast.media.maxEpisodesToKeep ?? 0
    }
}

extension APIClient {
    /// `GET /api/search/podcast`: podcasts in the directory matching `term`. Any account may ask.
    func findPodcasts(_ term: String, country: String) async throws -> [FoundPodcast] {
        try await send("api/search/podcast", query: [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "country", value: country),
        ]).decode([FoundPodcast].self)
    }

    /// Whether the account is an admin of the server. Only admins may add podcasts and change
    /// what the server does for them.
    func isAdmin() async throws -> Bool {
        struct Payload: Decodable {
            struct User: Decodable { let type: String }
            let user: User
        }
        let type = try await send("api/authorize", method: "POST").decode(Payload.self).user.type
        return type == "root" || type == "admin"
    }

    /// `POST /api/podcasts/feed`.
    func podcastFeed(_ url: String) async throws -> PodcastFeed {
        struct Body: Encodable { let rssFeed: String }
        struct Payload: Decodable { let podcast: PodcastFeed }
        return try await send("api/podcasts/feed", method: "POST", json: Body(rssFeed: url)).decode(Payload.self).podcast
    }

    /// `POST /api/podcasts`: adds the podcast to `library` and has the server fetch new episodes
    /// from now on. The request is the one the server's web app sends.
    func addPodcast(_ found: FoundPodcast, feed: PodcastFeed, to library: Library, folder: Library.Folder) async throws -> LibraryItem {
        struct Body: Encodable {
            struct Media: Encodable {
                struct Metadata: Encodable {
                    let title: String
                    let author: String
                    let description: String
                    let releaseDate: String
                    let genres: [String]
                    let feedUrl: String
                    let imageUrl: String
                    let itunesPageUrl: String
                    let itunesId: String
                    let itunesArtistId: String
                    let language: String
                    let explicit: Bool
                    let type: String
                }
                let metadata: Metadata
                let autoDownloadEpisodes = true
            }
            let path: String
            let folderId: String
            let libraryId: String
            let media: Media
        }
        let body = Body(
            path: PodcastDirectory.path(for: found.title, in: folder),
            folderId: folder.id, libraryId: library.id,
            media: .init(metadata: .init(
                title: found.title, author: found.artistName ?? "", description: found.description?.nonEmpty ?? feed.metadata.description ?? "",
                releaseDate: found.releaseDate ?? "", genres: found.genres ?? [], feedUrl: found.feedUrl ?? "",
                imageUrl: found.cover ?? "", itunesPageUrl: found.pageUrl ?? "", itunesId: found.itunesId.map(String.init) ?? "",
                itunesArtistId: found.artistId.map(String.init) ?? "", language: feed.metadata.language ?? "",
                explicit: found.explicit ?? false, type: feed.metadata.type ?? "episodic"
            ))
        )
        return try await send("api/podcasts", method: "POST", json: body).decode(LibraryItem.self)
    }

    /// `POST /api/podcasts/:id/download-episodes`, with episodes as the feed gave them.
    /// Changes what the server itself does for a podcast ("Update a Library Item's Media").
    func updatePodcast(_ podcastID: String, to settings: PodcastServerSettings) async throws {
        _ = try await send("api/items/\(podcastID)/media", method: "PATCH", json: settings)
    }

    /// Has the server check the feed now and download up to `limit` new episodes (0: all of
    /// them). Returns how many it found ("Check for New Episodes"; admins only).
    func checkNewEpisodes(of podcastID: String, limit: Int) async throws -> Int {
        struct Payload: Decodable {
            struct Found: Decodable {}
            let episodes: [Found]
        }
        return try await send("api/podcasts/\(podcastID)/checknew", query: [URLQueryItem(name: "limit", value: String(limit))])
            .decode(Payload.self).episodes.count
    }

    /// The episodes of the podcast the server is fetching or about to, each by what tells it
    /// from the others of its feed (`FeedEpisode.key`). From the library's download queue
    /// ("Get a Library's Podcast Episode Downloads"), which, unlike the podcast's own,
    /// includes the episode being fetched right now. The server may answer from its cache, as
    /// things stood before a download began (docs/UPSTREAM.md, item 9).
    func episodeDownloads(of podcast: LibraryItem) async throws -> [String] {
        struct Payload: Decodable {
            struct Download: Decodable {
                let libraryItemId: String?
                let guid: String?
                let url: String?
                let episodeDisplayTitle: String?
            }
            let currentDownload: Download?
            let queue: [Download]
        }
        let payload = try await send("api/libraries/\(podcast.libraryId)/episode-downloads").decode(Payload.self)
        return ([payload.currentDownload].compactMap(\.self) + payload.queue)
            .filter { $0.libraryItemId == podcast.id }
            .map { $0.guid?.nonEmpty ?? $0.url?.nonEmpty.map(FeedEpisode.clean) ?? $0.episodeDisplayTitle ?? "" }
    }

    func downloadEpisodes(_ episodes: [JSONValue], of podcastID: String) async throws {
        _ = try await send("api/podcasts/\(podcastID)/download-episodes", method: "POST", json: episodes)
    }
}

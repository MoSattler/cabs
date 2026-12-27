import Foundation

/// A book or a podcast in a library. List endpoints return it minified (counts, no chapters or
/// episodes); `GET /api/items/:id?expanded=1` fills in `chapters` or `episodes`.
public struct LibraryItem: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let libraryId: String
    public let mediaType: Library.MediaType
    /// Milliseconds since 1970: when the server found it. The Inbox uses it to spot new books.
    public let addedAt: Double?
    /// Milliseconds since 1970. Part of the cover URL, so an edited cover is fetched again.
    public let updatedAt: Double
    public let media: Media
    /// Set on items in episode shelves: the episode the shelf is about.
    public let recentEpisode: Episode?

    /// Identity in a list that may hold several episodes of one show: they share `id`, the show's.
    var listID: String { [id, recentEpisode?.id].compactMap(\.self).joined(separator: "/") }

    public struct Media: Codable, Sendable, Hashable {
        public let metadata: Metadata
        public let coverPath: String?
        public let duration: Double?
        public let numChapters: Int?
        public let numEpisodes: Int?
        public let chapters: [Chapter]?
        public let episodes: [Episode]?
        /// Expanded books: the audio files in order.
        public let tracks: [AudioTrack]?
        /// Podcasts: whether the server fetches new episodes by itself, when it looks (a cron
        /// expression), how many it fetches per look and how many it keeps (0: no limit), and
        /// when it last looked (milliseconds since 1970).
        public var autoDownloadEpisodes: Bool? = nil
        public var autoDownloadSchedule: String? = nil
        public var maxNewEpisodesToDownload: Int? = nil
        public var maxEpisodesToKeep: Int? = nil
        public var lastEpisodeCheck: Double? = nil
    }

    public struct Metadata: Codable, Sendable, Hashable {
        public let title: String
        /// The title as the server files it: "Study in Scarlet, A".
        public let titleIgnorePrefix: String?
        public let subtitle: String?
        /// Books.
        public let authorName: String?
        /// Podcasts.
        public let author: String?
        public let narratorName: String?
        public let seriesName: String?
        /// May contain HTML (podcast feeds, metadata providers).
        public let description: String?
        /// The description without markup; the server sends it for expanded books.
        public let descriptionPlain: String?
        /// Podcasts: the feed the server follows.
        public let feedUrl: String?
        /// Podcasts: the id in the iTunes directory.
        public let itunesId: String?
        /// Podcasts: "episodic", or "serial" for a show heard in order from its first episode.
        public let type: String?
    }

    public var title: String { media.metadata.title }
    /// What an A–Z list sorts and files it by.
    var sortTitle: String { media.metadata.titleIgnorePrefix.flatMap(\.nonEmpty) ?? title }
    public var author: String? { (media.metadata.authorName ?? media.metadata.author).flatMap(\.nonEmpty) }
    public var narrator: String? { media.metadata.narratorName.flatMap(\.nonEmpty) }
    public var series: String? { media.metadata.seriesName.flatMap(\.nonEmpty) }
    public var hasCover: Bool { media.coverPath != nil }
    var isSerial: Bool { media.metadata.type == "serial" }
}

public struct Chapter: Codable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let start: Double
    public let end: Double
    public let title: String
}

public struct Episode: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let libraryItemId: String
    public let title: String
    public let description: String?
    /// Milliseconds since 1970.
    public let publishedAt: Double?
    /// Milliseconds since 1970: when it arrived on the server. The Inbox uses it to spot new episodes.
    public let addedAt: Double?
    public let duration: Double?
    /// Expanded podcasts: the episode's file and chapters.
    public let audioTrack: AudioTrack?
    /// The file as lists of episodes carry it: its length and size, when `duration` is missing.
    public let audioFile: AudioFile?

    public struct AudioFile: Codable, Sendable, Hashable {
        /// The file's id on the server.
        public var ino: String? = nil
        public let duration: Double?
        public let metadata: AudioTrack.FileMetadata?
    }

    /// The episode's file on the server: its id there and its extension (".mp3").
    public var file: (ino: String, ext: String)? {
        guard let ino = audioTrack?.ino ?? audioFile?.ino else { return nil }
        return (ino, audioTrack?.metadata?.ext ?? audioFile?.metadata?.ext ?? "")
    }

    /// Seconds, from wherever the server put it.
    public var length: Double? { duration ?? audioTrack?.duration ?? audioFile?.duration }
    public var fileSize: Int64? { audioTrack?.metadata?.size ?? audioFile?.metadata?.size }
    public let chapters: [Chapter]?
    /// Where the episode's audio came from in the feed, and the feed's id for it. Missing for
    /// files that were put on the server by hand.
    public var enclosure: Enclosure? = nil
    public var guid: String? = nil

    public struct Enclosure: Codable, Sendable, Hashable {
        public let url: String?
    }

    public var publishedDate: Date? { publishedAt.map { Date(timeIntervalSince1970: $0 / 1000) } }
}

/// Where someone is in a book or episode, as the server records it.
public struct MediaProgress: Decodable, Sendable, Hashable {
    public let id: String
    public let libraryItemId: String
    public let episodeId: String?
    public let duration: Double
    public let progress: Double
    public let currentTime: Double
    public let isFinished: Bool
    /// Milliseconds since 1970.
    public let lastUpdate: Double?
    /// Set by "Remove from Continue Listening"; the server clears it when the position changes.
    public let hideFromContinueListening: Bool?

    /// Started, not finished, and not taken off the server's Continue Listening list.
    public var isInProgress: Bool { !isFinished && currentTime > 0 && hideFromContinueListening != true }
    /// Finished, or taken off that list before the end, until it is listened to or queued again.
    public var isPutAway: Bool { isFinished || currentTime > 0 && hideFromContinueListening == true }
    public var key: ProgressKey { ProgressKey(itemID: libraryItemId, episodeID: episodeId) }
    public var remaining: Double { max(duration - currentTime, 0) }
    /// Where listening picks up: something heard to the end starts over, as it does on the server.
    public var resumeTime: Double { isFinished ? 0 : currentTime }
}

/// Progress is per book, or per episode of a podcast.
public struct ProgressKey: Codable, Hashable, Sendable {
    public let itemID: String
    public let episodeID: String?

    public init(itemID: String, episodeID: String? = nil) {
        self.itemID = itemID
        self.episodeID = episodeID
    }
}

/// One page of `GET /api/libraries/:id/items`.
public struct ItemsPage: Decodable, Sendable {
    public let results: [LibraryItem]
    public let total: Int
}

/// One row of `GET /api/libraries/:id/personalized`. Only shelves of books, podcasts or episodes
/// are kept; series and author shelves hold other kinds of entities and decode with no items.
struct Shelf: Decodable {
    let id: String
    let items: [LibraryItem]

    private enum CodingKeys: String, CodingKey { case id, type, entities }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        let type = try container.decode(String.self, forKey: .type)
        items = ["book", "podcast", "episode"].contains(type)
            ? try container.decode([LibraryItem].self, forKey: .entities)
            : []
    }
}

struct MePayload: Decodable {
    let mediaProgress: [MediaProgress]
    let bookmarks: [Bookmark]?
}

/// A place someone marked in a book. The server identifies it by item and time.
public struct Bookmark: Codable, Sendable, Hashable, Identifiable {
    public let libraryItemId: String
    public let title: String
    /// Whole seconds from the start of the book.
    public let time: Int

    public var id: Int { time }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

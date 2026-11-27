import Foundation

/// A podcast found in the directory. Audiobookshelf asks iTunes and passes the answer on
/// (`GET /api/search/podcast`), so Cabs itself talks to nobody but the server.
struct FoundPodcast: Decodable, Sendable, Hashable, Identifiable {
    let id: Int
    let artistId: Int?
    let title: String
    let artistName: String?
    /// HTML, cleaned by the server.
    let description: String?
    let descriptionPlain: String?
    let releaseDate: String?
    let genres: [String]?
    /// Where the artwork is. Given to the server when the podcast is added; Cabs doesn't fetch it.
    let cover: String?
    let trackCount: Int?
    /// Missing for the few directory entries that have no feed to subscribe to.
    let feedUrl: String?
    let pageUrl: String?
    let explicit: Bool?

    /// "History · 400 episodes".
    var details: String {
        let genre = genres?.first { $0 != "Podcasts" }
        let count = trackCount.map { "\($0) episode\($0 == 1 ? "" : "s")" }
        return [genre, count].compactMap(\.self).joined(separator: " · ")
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
struct PodcastFeed: Decodable, Sendable {
    struct Metadata: Decodable, Sendable {
        let language: String?
        let type: String?
    }

    let metadata: Metadata
    let episodes: [JSONValue]

    /// The newest episode, by its publication time.
    var latestEpisode: JSONValue? {
        episodes.max { ($0["publishedAt"]?.number ?? 0) < ($1["publishedAt"]?.number ?? 0) }
    }
}

enum PodcastDirectory {
    /// The folder a podcast gets in its library: its title, made safe as a folder name the way
    /// Audiobookshelf's own web app does it (`$sanitizeFilename`).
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

extension APIClient {
    /// `GET /api/search/podcast`: podcasts in the directory matching `term`. Any account may ask.
    func findPodcasts(_ term: String, country: String) async throws -> [FoundPodcast] {
        try await send("api/search/podcast", query: [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "country", value: country),
        ]).decode([FoundPodcast].self)
    }

    /// Whether the account may add podcasts to the server: admins only.
    func canAddPodcasts() async throws -> Bool {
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
            path: folder.fullPath + "/" + PodcastDirectory.folderName(for: found.title),
            folderId: folder.id, libraryId: library.id,
            media: .init(metadata: .init(
                title: found.title, author: found.artistName ?? "", description: found.description ?? "",
                releaseDate: found.releaseDate ?? "", genres: found.genres ?? [], feedUrl: found.feedUrl ?? "",
                imageUrl: found.cover ?? "", itunesPageUrl: found.pageUrl ?? "", itunesId: String(found.id),
                itunesArtistId: found.artistId.map(String.init) ?? "", language: feed.metadata.language ?? "",
                explicit: found.explicit ?? false, type: feed.metadata.type ?? "episodic"
            ))
        )
        return try await send("api/podcasts", method: "POST", json: body).decode(LibraryItem.self)
    }

    /// `POST /api/podcasts/:id/download-episodes`, with episodes as the feed gave them.
    func downloadEpisodes(_ episodes: [JSONValue], of podcastID: String) async throws {
        _ = try await send("api/podcasts/\(podcastID)/download-episodes", method: "POST", json: episodes)
    }
}

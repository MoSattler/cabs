import Foundation

/// `POST /api/items/:id/play[/:episodeId]`: a server-side listening session. Its tracks are
/// served at `/public/session/:id/track/:index` without a token (the session id is the key),
/// so a long listen doesn't break when the access token expires. Closing the session ends that.
public struct PlaybackSession: Decodable, Sendable {
    public let id: String
    public let libraryItemId: String
    public let episodeId: String?
    public let displayTitle: String
    public let displayAuthor: String?
    public let duration: Double
    /// Where the server says to start: the saved position, or 0 for finished items.
    public let currentTime: Double
    public let chapters: [Chapter]
    public let audioTracks: [AudioTrack]
    /// 0 direct play, 1 direct stream, 2 transcode (HLS), 3 local.
    public let playMethod: Int
    /// The item, expanded; used for the cover and titles.
    public let libraryItem: LibraryItem?

    public var isDirectPlay: Bool { playMethod == 0 }
}

public struct AudioTrack: Codable, Sendable, Hashable {
    public let index: Int
    public let startOffset: Double
    public let duration: Double
    public let mimeType: String?
    /// The file's id on the server, for downloading it.
    public var ino: String?
    /// "The URL path of the audio file": the file itself, or the HLS playlist of a transcode.
    public var contentUrl: String?
    public var metadata: FileMetadata?

    public struct FileMetadata: Codable, Sendable, Hashable {
        /// ".mp3", ".m4b", …
        public let ext: String?
        public let size: Int64?
    }

    init(index: Int, startOffset: Double, duration: Double, mimeType: String?, ino: String? = nil, contentUrl: String? = nil, metadata: FileMetadata? = nil) {
        self.index = index
        self.startOffset = startOffset
        self.duration = duration
        self.mimeType = mimeType
        self.ino = ino
        self.contentUrl = contentUrl
        self.metadata = metadata
    }
}

/// Formats Cabs asks the server for as they are; the server converts anything else to an HLS
/// stream. Written by hand rather than taken from `AVURLAsset.audiovisualMIMETypes()`: current
/// iOS also lists `audio/ogg`, but AVPlayer can't keep exact time in an Ogg file it is streaming
/// unless it downloads the whole file first (measurements in docs/UPSTREAM.md).
let supportedMimeTypes = [
    "audio/mpeg", "audio/mp4", "audio/m4b", "audio/x-m4b", "audio/x-m4a", "audio/aac",
    "audio/flac", "audio/x-flac", "audio/wav", "audio/x-wav", "audio/aiff", "audio/x-aiff",
]

extension APIClient {
    public func startPlayback(itemID: String, episodeID: String?, deviceID: String) async throws -> PlaybackSession {
        struct DeviceInfo: Encodable {
            let deviceId: String
            let clientName = "Cabs"
            let clientVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        }
        struct Body: Encodable {
            let deviceInfo: DeviceInfo
            let mediaPlayer = "AVPlayer"
            let forceDirectPlay = false
            let supportedMimeTypes: [String]
        }
        let path = ["api/items", itemID, "play", episodeID].compactMap(\.self).joined(separator: "/")
        let body = Body(deviceInfo: DeviceInfo(deviceId: deviceID), supportedMimeTypes: supportedMimeTypes)
        return try await send(path, method: "POST", json: body).decode(PlaybackSession.self)
    }

    /// Whether the server still has the session ("Get an Open Session"). HEAD, because the answer
    /// to GET holds the whole book, or the podcast with all its episodes. Only a 404 says that it
    /// doesn't: a proxy in between may refuse the question.
    public func hasSession(_ sessionID: String) async throws -> Bool {
        do {
            _ = try await send("api/session/\(sessionID)", method: "HEAD")
            return true
        } catch CabsError.server(let status, _) where (400..<500).contains(status) {
            return status != 404
        }
    }

    /// Reports position and seconds actually listened since the last sync. The server stores
    /// progress and marks the item finished near the end.
    public func syncSession(_ sessionID: String, currentTime: Double, timeListened: Double, duration: Double) async throws {
        _ = try await send("api/session/\(sessionID)/sync", method: "POST", json: SyncBody(currentTime: currentTime, timeListened: timeListened, duration: duration))
    }

    public func closeSession(_ sessionID: String, currentTime: Double, timeListened: Double, duration: Double) async throws {
        _ = try await send("api/session/\(sessionID)/close", method: "POST", json: SyncBody(currentTime: currentTime, timeListened: timeListened, duration: duration))
    }

    /// Closes a session with nothing to report: the server keeps the position it has.
    public func closeSession(_ sessionID: String) async throws {
        _ = try await send("api/session/\(sessionID)/close", method: "POST")
    }

    /// A book's bookmarks, in order.
    public func bookmarks(itemID: String) async throws -> [Bookmark] {
        let all = try await send("api/me").decode(MePayload.self).bookmarks ?? []
        return all.filter { $0.libraryItemId == itemID }.sorted { $0.time < $1.time }
    }

    public func addBookmark(itemID: String, time: Int, title: String) async throws -> Bookmark {
        struct Body: Encodable { let time: Int; let title: String }
        return try await send("api/me/item/\(itemID)/bookmark", method: "POST", json: Body(time: time, title: title)).decode(Bookmark.self)
    }

    public func removeBookmark(_ bookmark: Bookmark) async throws {
        _ = try await send("api/me/item/\(bookmark.libraryItemId)/bookmark/\(bookmark.time)", method: "DELETE")
    }

    /// Where AVPlayer gets a session's audio. Neither address needs a token: the session id
    /// is the key, so a long listen doesn't break when the access token expires.
    /// - Direct play: `/public/session/<session>/track/<index>`, the endpoint the server added
    ///   for players in 2.22 (advplyr/audiobookshelf#4263) and the official apps use.
    /// - Transcode: the track's own `contentUrl`, the server's HLS playlist.
    public nonisolated func audioURL(session: PlaybackSession, track: AudioTrack) throws -> URL {
        if session.isDirectPlay {
            return serverURL.appending(path: "public/session/\(session.id)/track/\(track.index)")
        }
        guard let path = track.contentUrl else { throw CabsError.unsupportedAudioFormat }
        return serverURL.appending(path: path.trimmingPrefix("/"))
    }
}

private struct SyncBody: Encodable {
    let currentTime: Double
    let timeListened: Double
    let duration: Double
}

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
    /// `/api/items/:id/file/:ino`: the file itself, for downloading (needs the token).
    public var contentUrl: String?
    public var metadata: FileMetadata?

    public struct FileMetadata: Codable, Sendable, Hashable {
        /// ".mp3", ".m4b", …
        public let ext: String?
        public let size: Int64?
    }

    init(index: Int, startOffset: Double, duration: Double, mimeType: String?, contentUrl: String? = nil, metadata: FileMetadata? = nil) {
        self.index = index
        self.startOffset = startOffset
        self.duration = duration
        self.mimeType = mimeType
        self.contentUrl = contentUrl
        self.metadata = metadata
    }
}

/// Formats AVPlayer plays natively; anything else would need the server's HLS transcode.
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

    /// Reports position and seconds actually listened since the last sync. The server stores
    /// progress and marks the item finished near the end.
    public func syncSession(_ sessionID: String, currentTime: Double, timeListened: Double, duration: Double) async throws {
        _ = try await send("api/session/\(sessionID)/sync", method: "POST", json: SyncBody(currentTime: currentTime, timeListened: timeListened, duration: duration))
    }

    public func closeSession(_ sessionID: String, currentTime: Double, timeListened: Double, duration: Double) async throws {
        _ = try await send("api/session/\(sessionID)/close", method: "POST", json: SyncBody(currentTime: currentTime, timeListened: timeListened, duration: duration))
    }

    /// Saves a position without a session, for when the session is gone (server restarted).
    /// A position within a second of the end counts as finished; anything else as not finished.
    public func updateProgress(itemID: String, episodeID: String?, currentTime: Double, duration: Double) async throws {
        struct Body: Encodable { let currentTime: Double; let duration: Double; let progress: Double; let isFinished: Bool }
        let path = ["api/me/progress", itemID, episodeID].compactMap(\.self).joined(separator: "/")
        let progress = duration > 0 ? min(currentTime / duration, 1) : 0
        let finished = duration > 0 && currentTime >= duration - 1
        _ = try await send(path, method: "PATCH", json: Body(currentTime: currentTime, duration: duration, progress: progress, isFinished: finished))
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

    /// The HLS playlist of a session the server converts on the fly. Like the tracks, it needs
    /// no token: the session id is the key.
    public nonisolated func streamURL(session: PlaybackSession) -> URL {
        serverURL.appending(path: "hls/\(session.id)/output.m3u8")
    }

    /// The stream's pieces in order, read from its playlist: where each starts and its address.
    func streamSegments(session: PlaybackSession) async throws -> [StreamSegment] {
        let playlistURL = streamURL(session: session)
        let (data, response) = try await URLSession.shared.data(from: playlistURL)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw CabsError.unsupportedAudioFormat }
        return StreamSegment.parse(playlist: String(decoding: data, as: UTF8.self), relativeTo: playlistURL)
    }

    public nonisolated func trackURL(session: PlaybackSession, track: AudioTrack) -> URL {
        serverURL.appending(path: "public/session/\(session.id)/track/\(track.index)")
    }
}

/// One piece of a converted (HLS) stream. The server makes them as it goes, starting where
/// playback starts, so a piece may not exist yet when it is first asked for.
struct StreamSegment: Equatable {
    let start: Double
    let url: URL

    /// Reads `#EXTINF:<seconds>,` + file name pairs from a media playlist.
    static func parse(playlist: String, relativeTo base: URL) -> [StreamSegment] {
        var segments: [StreamSegment] = []
        var start = 0.0
        var duration: Double?
        for line in playlist.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("#EXTINF:") {
                duration = Double(line.dropFirst("#EXTINF:".count).prefix { $0 != "," })
            } else if !line.hasPrefix("#"), let length = duration, let url = URL(string: line, relativeTo: base)?.absoluteURL {
                segments.append(StreamSegment(start: start, url: url))
                start += length
                duration = nil
            }
        }
        return segments
    }
}

private struct SyncBody: Encodable {
    let currentTime: Double
    let timeListened: Double
    let duration: Double
}

import Foundation
import Observation
import os

/// Listening the server hasn't heard about: done with no connection, or whose sync failed.
/// Each book or episode has at most one such session waiting. It is sent with
/// `POST /api/session/local`, Audiobookshelf's way to sync sessions recorded on a device: the
/// server adds the time listened to its history and updates the position unless it has a newer
/// one. The outbox also remembers the last position this device knows for each download, so
/// offline playback starts in the right place. Stored per account.
@MainActor
@Observable
public final class ProgressOutbox {
    /// A listening session recorded on the device.
    struct LocalSession: Codable, Equatable {
        /// The id the server will know this session by (a UUID, as the server requires).
        let id: String
        let title: String
        let startTime: Double
        /// Milliseconds since 1970.
        let startedAt: Double
        var currentTime: Double
        var duration: Double
        /// Seconds actually listened, in total for this session.
        var timeListening: Double
        /// Milliseconds since 1970; the server compares it with its own last update.
        var updatedAt: Double
    }

    private(set) var pending: [ProgressKey: LocalSession] = [:]
    /// Last known position per book or episode: from the server, or from playing here.
    private var known: [ProgressKey: Double] = [:]
    private let fileURL: URL?

    /// `fileURL` nil keeps the outbox in memory only (tests, previews).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            pending = Dictionary(stored.pending.map { ($0.key, $0.session) }, uniquingKeysWith: { $1 })
            known = Dictionary(stored.known.map { ($0.key, $0.time) }, uniquingKeysWith: { $1 })
        }
    }

    /// Where to start when the server can't be asked: what's waiting to be sent, else the last
    /// known position.
    func startPosition(for key: ProgressKey) -> Double? {
        pending[key]?.currentTime ?? known[key]
    }

    /// The position the player just reached, whether or not it could be sent.
    func note(_ key: ProgressKey, currentTime: Double) {
        guard known[key] != currentTime else { return }
        known[key] = currentTime
        save()
    }

    /// Notes the server's positions for `keys` (the downloads), for starting offline later.
    /// A finished item starts over, as it does on the server.
    func remember(_ progress: [ProgressKey: MediaProgress], for keys: some Sequence<ProgressKey>) {
        var changed = false
        for key in keys where pending[key] == nil {
            let time = progress[key].map { $0.isFinished ? 0 : $0.currentTime }
            if known[key] != time {
                known[key] = time
                changed = true
            }
        }
        if changed { save() }
    }

    /// Listening the server didn't get: `listened` more seconds, now at `currentTime`.
    /// `startTime` is where it began; it is used when this starts a new session.
    func record(_ key: ProgressKey, title: String, startTime: Double, currentTime: Double, duration: Double, listened: Double, at now: Date = Date()) {
        // Nothing new since the last record (closing after a pause): keep its time stamp, which
        // the server compares with its own.
        if listened <= 0, let waiting = pending[key], abs(waiting.currentTime - currentTime) < 0.5 { return }
        let timestamp = (now.timeIntervalSince1970 * 1000).rounded()
        var session = pending[key] ?? LocalSession(
            id: UUID().uuidString.lowercased(), title: title, startTime: startTime,
            startedAt: timestamp - listened * 1000, currentTime: currentTime, duration: duration,
            timeListening: 0, updatedAt: timestamp
        )
        session.currentTime = currentTime
        session.duration = duration
        session.timeListening += listened
        session.updatedAt = timestamp
        pending[key] = session
        known[key] = currentTime
        save()
    }

    /// Sends what's waiting. A session that grew while it was being sent stays, and updates the
    /// same session on the server next time.
    func flush(client: APIClient, deviceID: String) async {
        for (key, session) in pending {
            do {
                try await client.syncLocalSession(session, key: key, deviceID: deviceID)
            } catch CabsError.server(status: 500, _) {
                // Documented answer when the server no longer has the book or episode.
                Logger.playback.notice("Dropped listening on \(key.logID, privacy: .public): the server no longer has it")
            } catch {
                Logger.playback.notice("Listening on \(key.logID, privacy: .public) not sent yet: \(error.logDescription, privacy: .public)")
                continue
            }
            if pending[key] == session {
                pending[key] = nil
                save()
            }
        }
    }

    private struct Stored: Codable {
        struct Pending: Codable {
            let key: ProgressKey
            let session: LocalSession
        }
        struct Known: Codable {
            let key: ProgressKey
            let time: Double
        }
        var pending: [Pending]
        var known: [Known]
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let stored = Stored(
                pending: pending.map { Stored.Pending(key: $0.key, session: $0.value) },
                known: known.map { Stored.Known(key: $0.key, time: $0.value) }
            )
            try JSONEncoder().encode(stored).write(to: fileURL, options: .atomic)
        } catch {
            // Kept in memory for this launch; the next record tries again.
        }
    }
}

extension APIClient {
    /// `POST /api/session/local` ("Sync a Local Session" in the API docs).
    func syncLocalSession(_ session: ProgressOutbox.LocalSession, key: ProgressKey, deviceID: String) async throws {
        struct DeviceInfo: Encodable {
            let deviceId: String
            let clientName = "Cabs"
        }
        struct Body: Encodable {
            let id: String
            let libraryItemId: String
            let episodeId: String?
            let mediaType: String
            let displayTitle: String
            let duration: Double
            let playMethod = 3 // local
            let mediaPlayer = "AVPlayer"
            let startTime: Double
            let currentTime: Double
            let timeListening: Double
            let startedAt: Double
            let updatedAt: Double
            let deviceInfo: DeviceInfo
        }
        _ = try await send("api/session/local", method: "POST", json: Body(
            id: session.id, libraryItemId: key.itemID, episodeId: key.episodeID,
            mediaType: key.episodeID == nil ? "book" : "podcast", displayTitle: session.title,
            duration: session.duration, startTime: session.startTime, currentTime: session.currentTime,
            timeListening: session.timeListening, startedAt: session.startedAt, updatedAt: session.updatedAt,
            deviceInfo: DeviceInfo(deviceId: deviceID)
        ))
    }
}

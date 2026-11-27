import Foundation
import Observation

/// What the player recorded that the server may not have yet: positions whose sync failed, and
/// listening done with no connection at all. It goes to the server later. Offline listening is
/// sent as a session, so the server counts the time listened as well as the position; the
/// server keeps its own position when another device has listened since. It also remembers the
/// last position this device knows for each download, so offline playback starts in the right
/// place. Stored per account.
@MainActor
@Observable
public final class ProgressOutbox {
    /// Listening that happened without a server session.
    struct OfflineListening: Codable, Equatable {
        /// The id the server will know this session by.
        let sessionID: String
        let title: String
        let startTime: Double
        /// Milliseconds since 1970.
        let startedAt: Double
        /// Seconds actually listened, in total for this session.
        var timeListening: Double
    }

    struct Position: Codable, Equatable {
        var currentTime: Double
        var duration: Double
        /// Milliseconds since 1970, comparable with the server's `lastUpdate`.
        var recordedAt: Double
        var offline: OfflineListening?
    }

    private(set) var pending: [ProgressKey: Position] = [:]
    /// Last known position per book or episode: from the server, or from playing here.
    private var known: [ProgressKey: Double] = [:]
    private let fileURL: URL?

    /// `fileURL` nil keeps the outbox in memory only (tests, previews).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            pending = Dictionary(stored.pending.map { ($0.key, $0.position) }, uniquingKeysWith: { $1 })
            known = Dictionary(stored.known.map { ($0.key, $0.time) }, uniquingKeysWith: { $1 })
        }
    }

    /// Where to start when the server can't be asked: what's waiting to be sent, else the last
    /// known position.
    func startPosition(for key: ProgressKey) -> Double? {
        pending[key]?.currentTime ?? known[key]
    }

    /// Notes the server's positions for `keys` (the downloads), for starting offline later.
    /// A finished item starts over, as it does on the server.
    func remember(_ progress: [ProgressKey: MediaProgress], for keys: some Sequence<ProgressKey>) {
        var changed = false
        for key in keys {
            let time = progress[key].map { $0.isFinished ? 0 : $0.currentTime }
            if known[key] != time, pending[key] == nil {
                known[key] = time
                changed = true
            }
        }
        if changed { save() }
    }

    /// A position the player is about to send through its server session.
    /// Returns the time it was recorded, for `delivered`.
    @discardableResult
    func record(_ key: ProgressKey, currentTime: Double, duration: Double, at now: Date = Date()) -> Double {
        let recordedAt = Self.milliseconds(now)
        pending[key] = Position(currentTime: currentTime, duration: duration, recordedAt: recordedAt, offline: pending[key]?.offline)
        known[key] = currentTime
        save()
        return recordedAt
    }

    /// A position reached while listening with no server session, after `listened` more seconds.
    /// `startTime` is where that listening began; it is used when this starts a new session.
    func recordOffline(_ key: ProgressKey, title: String, startTime: Double, currentTime: Double, duration: Double, listened: Double, at now: Date = Date()) {
        // Nothing new since the last record (closing after a pause): keep its time stamp.
        if listened <= 0, let existing = pending[key], abs(existing.currentTime - currentTime) < 0.5 { return }
        guard listened > 0 || pending[key]?.offline != nil else {
            // Moved without listening (a seek while paused): a position, not a session.
            record(key, currentTime: currentTime, duration: duration, at: now)
            return
        }
        let recordedAt = Self.milliseconds(now)
        var offline = pending[key]?.offline ?? OfflineListening(
            sessionID: UUID().uuidString.lowercased(), title: title, startTime: startTime,
            startedAt: recordedAt - listened * 1000, timeListening: 0
        )
        offline.timeListening += listened
        pending[key] = Position(currentTime: currentTime, duration: duration, recordedAt: recordedAt, offline: offline)
        known[key] = currentTime
        save()
    }

    /// The server has the position recorded at `recordedAt`. Offline listening stays until
    /// `flush` has sent it, because the time listened still has to reach the server.
    func delivered(_ key: ProgressKey, recordedAt: Double) {
        guard let position = pending[key], position.recordedAt <= recordedAt, position.offline == nil else { return }
        pending[key] = nil
        save()
    }

    func position(for key: ProgressKey) -> Position? {
        pending[key]
    }

    /// Sends what's waiting. Offline listening goes as a session; a bare position is skipped
    /// (and forgotten) when the server's is newer.
    func flush(client: APIClient, deviceID: String) async {
        guard !pending.isEmpty else { return }
        var serverProgress: [ProgressKey: MediaProgress]?
        for (key, position) in pending {
            if let offline = position.offline {
                do {
                    try await client.syncOfflineSession(key: key, position: position, offline: offline, deviceID: deviceID)
                } catch CabsError.server(status: 500) {
                    // The server no longer has the book or episode.
                } catch {
                    continue
                }
                // More listening recorded meanwhile stays, and updates the same session next time.
                if pending[key] == position { remove(key) }
            } else {
                if serverProgress == nil { serverProgress = try? await client.mediaProgress() }
                guard let serverProgress else { return }
                let isNewer = (serverProgress[key]?.lastUpdate ?? 0) < position.recordedAt
                if isNewer, (try? await client.updateProgress(itemID: key.itemID, episodeID: key.episodeID, currentTime: position.currentTime, duration: position.duration)) == nil {
                    continue
                }
                delivered(key, recordedAt: position.recordedAt)
            }
        }
    }

    private func remove(_ key: ProgressKey) {
        pending[key] = nil
        save()
    }

    private static func milliseconds(_ date: Date) -> Double {
        (date.timeIntervalSince1970 * 1000).rounded()
    }

    private struct Stored: Codable {
        struct Pending: Codable {
            let key: ProgressKey
            let position: Position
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
                pending: pending.map { Stored.Pending(key: $0.key, position: $0.value) },
                known: known.map { Stored.Known(key: $0.key, time: $0.value) }
            )
            try JSONEncoder().encode(stored).write(to: fileURL, options: .atomic)
        } catch {
            // Kept in memory for this launch; the next record tries again.
        }
    }
}

extension APIClient {
    /// `POST /api/session/local`: a listening session that happened on the device. The server
    /// adds it to the listening history and updates progress unless it has something newer.
    func syncOfflineSession(key: ProgressKey, position: ProgressOutbox.Position, offline: ProgressOutbox.OfflineListening, deviceID: String) async throws {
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
            id: offline.sessionID, libraryItemId: key.itemID, episodeId: key.episodeID,
            mediaType: key.episodeID == nil ? "book" : "podcast", displayTitle: offline.title,
            duration: position.duration, startTime: offline.startTime, currentTime: position.currentTime,
            timeListening: offline.timeListening, startedAt: offline.startedAt, updatedAt: position.recordedAt,
            deviceInfo: DeviceInfo(deviceId: deviceID)
        ))
    }
}

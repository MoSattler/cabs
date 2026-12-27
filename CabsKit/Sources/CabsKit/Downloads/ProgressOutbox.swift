import Foundation
import Observation
import os

/// Listening the server hasn't heard about: done without a session, or whose sync failed.
/// Each book or episode has at most one such session waiting. It is sent with
/// `POST /api/session/local`, Audiobookshelf's way to sync sessions recorded on a device: the
/// server keeps the time listened in its history and updates the position unless it has a newer
/// one. While the listening goes on, the same session is sent again and grows there. The outbox
/// also knows where everything stands, from the server and from playing here: the screens show
/// it, and offline playback starts there. Stored per account.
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
    /// What was sent of sessions that may still grow. Not stored.
    private var sent: [ProgressKey: LocalSession] = [:]
    /// Last known position per book or episode: from the server, or from playing here.
    private var known: [ProgressKey: Double] = [:]
    /// Heard to the end or marked as played: it starts over, so it has no position. Not stored.
    private(set) var finished: Set<ProgressKey> = []
    private let fileURL: URL?
    /// The latest pass of `flush`, and the one that hasn't begun.
    private var lastPass: Task<Void, Never>?
    private var nextPass: Task<Void, Never>?

    /// `fileURL` nil keeps the outbox in memory only (tests, previews).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            pending = Dictionary(stored.pending.map { ($0.key, $0.session) }, uniquingKeysWith: { $1 })
            known = Dictionary(stored.known.map { ($0.key, $0.time) }, uniquingKeysWith: { $1 })
        }
    }

    /// Where listening picks up, as far as this device knows. nil for what wasn't started, or is
    /// finished.
    func startPosition(for key: ProgressKey) -> Double? {
        known[key]
    }

    /// The position the player just reached, whether or not it could be sent; nil is the end.
    func note(_ key: ProgressKey, currentTime: Double?) {
        if currentTime == nil { finished.insert(key) } else { finished.remove(key) }
        guard known[key] != currentTime else { return }
        known[key] = currentTime
        save()
    }

    /// Asks the server where everything stands.
    @discardableResult
    func refresh(client: APIClient) async throws -> [ProgressKey: MediaProgress] {
        let progress = try await client.mediaProgress()
        remember(progress)
        return progress
    }

    /// Notes what the server says. Listening still waiting here is newer. A finished item starts
    /// over, as it does on the server.
    func remember(_ progress: [ProgressKey: MediaProgress]) {
        var positions = progress.mapValues(\.resumeTime).filter { $0.value > 0 }
        for key in pending.keys { positions[key] = known[key] }
        finished = Set(progress.values.filter(\.isFinished).map(\.key)).subtracting(pending.keys).union(finished.intersection(pending.keys))
        guard positions != known else { return }
        known = positions
        save()
    }

    /// Listening to `key` begins: what was sent of it before was another session.
    func beginSession(for key: ProgressKey) {
        sent[key] = nil
    }

    /// Listening the server didn't get: `listened` more seconds, now at `currentTime`.
    /// `startTime` is where it began; it is used when this starts a new session.
    func record(_ key: ProgressKey, title: String, startTime: Double, currentTime: Double, duration: Double, listened: Double, at now: Date = Date()) {
        // Nothing new since the last record (closing after a pause): keep its time stamp, which
        // the server compares with its own.
        if listened <= 0, let waiting = pending[key], abs(waiting.currentTime - currentTime) < 0.5 { return }
        let timestamp = (now.timeIntervalSince1970 * 1000).rounded()
        var session = pending[key] ?? sent[key] ?? LocalSession(
            id: UUID().uuidString.lowercased(), title: title, startTime: startTime,
            startedAt: timestamp - listened * 1000, currentTime: currentTime, duration: duration,
            timeListening: 0, updatedAt: timestamp
        )
        session.currentTime = currentTime
        session.duration = duration
        session.timeListening += listened
        session.updatedAt = timestamp
        pending[key] = session
        if !finished.contains(key) { known[key] = currentTime }
        save()
    }

    /// Sends what's waiting, in passes that run one after another, so nothing old arrives after
    /// something newer. All who ask during one share the next.
    func flush(client: APIClient, deviceID: String) async {
        if let nextPass { return await nextPass.value }
        let pass = Task { [lastPass] in
            await lastPass?.value
            nextPass = nil
            await send(client: client, deviceID: deviceID)
        }
        lastPass = pass
        nextPass = pass
        await pass.value
    }

    /// A session that grew while it was being sent stays, and updates the same session on the
    /// server next time. When the server can't be reached, all of them wait.
    private func send(client: APIClient, deviceID: String) async {
        for (key, session) in pending {
            do {
                try await client.syncLocalSession(session, key: key, deviceID: deviceID)
            } catch CabsError.server(status: 500, _) {
                // Documented answer when the server no longer has the book or episode.
                Logger.playback.notice("Dropped listening on \(key.logID, privacy: .public): the server no longer has it")
            } catch {
                Logger.playback.notice("Listening on \(key.logID, privacy: .public) not sent yet: \(error.logDescription, privacy: .public)")
                if case CabsError.network = error { return }
                continue
            }
            sent[key] = session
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

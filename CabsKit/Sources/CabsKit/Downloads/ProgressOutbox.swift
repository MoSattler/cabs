import Foundation
import Observation

/// Positions the player recorded that the server may not have yet: while offline, or when a
/// sync failed. They go to the server later, unless the server has heard something newer
/// since (another device kept listening). Stored per account.
@MainActor
@Observable
public final class ProgressOutbox {
    struct Position: Codable, Equatable {
        var currentTime: Double
        var duration: Double
        /// Milliseconds since 1970, comparable with the server's `lastUpdate`.
        var recordedAt: Double
    }

    private(set) var pending: [ProgressKey: Position] = [:]
    private let fileURL: URL?

    public init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([Stored].self, from: data) {
            pending = Dictionary(stored.map { ($0.key, $0.position) }, uniquingKeysWith: { $1 })
        }
    }

    /// Application Support/Cabs/outbox-<user id>.json
    public static func file(userID: String) -> URL {
        URL.applicationSupportDirectory
            .appending(path: "Cabs", directoryHint: .isDirectory)
            .appending(path: "outbox-\(userID).json")
    }

    /// Returns the time the position was recorded, for `delivered`.
    @discardableResult
    func record(_ key: ProgressKey, currentTime: Double, duration: Double, at now: Date = Date()) -> Double {
        let recordedAt = (now.timeIntervalSince1970 * 1000).rounded()
        pending[key] = Position(currentTime: currentTime, duration: duration, recordedAt: recordedAt)
        save()
        return recordedAt
    }

    /// The server has the position recorded at `recordedAt` (or a later one is still waiting).
    func delivered(_ key: ProgressKey, recordedAt: Double) {
        guard let position = pending[key], position.recordedAt <= recordedAt else { return }
        pending[key] = nil
        save()
    }

    func position(for key: ProgressKey) -> Position? {
        pending[key]
    }

    /// Sends what's waiting. Skips (and forgets) positions older than the server's.
    func flush(client: APIClient) async {
        guard !pending.isEmpty, let server = try? await client.mediaProgress() else { return }
        for (key, position) in pending {
            if let known = server[key], (known.lastUpdate ?? 0) >= position.recordedAt {
                delivered(key, recordedAt: position.recordedAt)
                continue
            }
            if (try? await client.updateProgress(itemID: key.itemID, episodeID: key.episodeID, currentTime: position.currentTime, duration: position.duration)) != nil {
                delivered(key, recordedAt: position.recordedAt)
            }
        }
    }

    private struct Stored: Codable {
        let key: ProgressKey
        let position: Position
    }

    private func save() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(pending.map { Stored(key: $0.key, position: $0.value) }).write(to: fileURL, options: .atomic)
        } catch {
            // Kept in memory for this launch; the next record tries again.
        }
    }
}

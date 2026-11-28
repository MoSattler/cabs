import Foundation
import Observation

/// What one podcast is set to do: where its new episodes go, and how its episodes play.
struct ShowSettings: Codable, Equatable {
    enum Route: String, Codable, CaseIterable, Sendable {
        case inbox, queue, archive
    }

    var route: Route = .inbox
    /// Playback speed for this show; nil uses the default speed.
    var speed: Float?
    /// Seconds to skip at the start of each episode.
    var skipIntro: Double = 0
}

/// Per-podcast settings, stored on this device, one file per account.
@MainActor
@Observable
final class ShowSettingsStore {
    private var settings: [String: ShowSettings] = [:]
    private let fileURL: URL?

    /// `fileURL` nil keeps the settings in memory only (tests, previews).
    init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            settings = (try? JSONDecoder().decode([String: ShowSettings].self, from: data)) ?? [:]
        }
    }

    func settings(for podcastID: String) -> ShowSettings {
        settings[podcastID] ?? ShowSettings()
    }

    func update(_ podcastID: String, _ change: (inout ShowSettings) -> Void) {
        var updated = settings(for: podcastID)
        change(&updated)
        settings[podcastID] = updated == ShowSettings() ? nil : updated
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(settings).write(to: fileURL, options: .atomic)
        } catch {
            // Kept for this launch; the next change tries again.
        }
    }
}

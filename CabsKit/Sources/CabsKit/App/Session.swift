import Foundation

/// Everything that lives as long as one signed-in account: the API client, the player and the
/// per-account stores. Created by `AppModel` at sign-in or launch, so downloads and playback
/// don't depend on any screen being shown.
@MainActor
public final class Session: Identifiable {
    /// Where a session keeps its state.
    public enum Storage: Sendable {
        /// Application Support, and a background URLSession for downloads. The app.
        case device
        /// Memory and a temporary folder. Tests and previews.
        case temporary
    }

    public nonisolated let id = UUID()
    public let client: APIClient
    let queue: QueueStore
    let shows: ShowSettingsStore
    let inbox: InboxStore
    let downloads: DownloadManager
    let outbox: ProgressOutbox
    let player: Player
    /// A stable id for this install, so the server sees one device across launches.
    let deviceID: String

    init(client: APIClient, storage: Storage) {
        self.client = client
        let userID = client.userID
        let support = URL.applicationSupportDirectory.appending(path: "Cabs", directoryHint: .isDirectory)
        func file(_ name: String) -> URL? {
            storage == .device ? support.appending(path: "\(name)-\(userID).json") : nil
        }
        deviceID = Self.storedDeviceID()
        queue = QueueStore(fileURL: file("queue"))
        shows = ShowSettingsStore(fileURL: file("shows"))
        inbox = InboxStore(fileURL: file("inbox"), shows: shows)
        outbox = ProgressOutbox(fileURL: file("outbox"))
        switch storage {
        case .device:
            downloads = DownloadManager(
                client: client,
                root: support.appending(path: "Downloads/\(userID)", directoryHint: .isDirectory),
                configuration: DownloadManager.backgroundConfiguration(userID: userID)
            )
        case .temporary:
            downloads = DownloadManager(
                client: client,
                root: FileManager.default.temporaryDirectory.appending(path: "cabs-downloads-\(UUID().uuidString)", directoryHint: .isDirectory),
                configuration: .ephemeral
            )
        }
        player = Player(client: client, queue: queue, downloads: downloads, outbox: outbox, shows: shows, deviceID: deviceID)
    }

    /// On launch and whenever the app comes to the front: sends what was listened to offline,
    /// then looks for new books and episodes. Offline, both simply wait for the next time.
    func refresh() async {
        await outbox.flush(client: client, deviceID: deviceID)
        guard let progress = try? await client.mediaProgress() else { return }
        outbox.remember(progress, for: downloads.keys)
        queue.removeFinished(progress.filter { $0.key != player.currentKey })
        try? await inbox.refresh(client: client, queue: queue, progress: progress)
    }

    /// Saves the position and stops playback and transfers (sign-out, or the session expired).
    func end() async {
        await player.stop()
        downloads.stop()
    }

    static func storedDeviceID() -> String {
        if let id = UserDefaults.standard.string(forKey: "deviceID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "deviceID")
        return id
    }
}

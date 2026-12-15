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
    let feeds: PodcastFeeds
    let fetcher: EpisodeFetcher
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
        feeds = PodcastFeeds(client: client)
        fetcher = EpisodeFetcher(client: client, player: player)
        // An episode the server was fetching is there: into the Inbox, without being asked.
        fetcher.onArrival = { [weak self] in await self?.refresh() }
        // Everything in the Queue is on the device, as in Castro.
        queue.onChange = { [weak self] in self?.keepQueueDownloaded() }
        // What the server no longer has leaves the Inbox too.
        player.onDrop = { [weak self] in self?.inbox.remove($0) }
        keepQueueDownloaded()
    }

    /// On launch and whenever the app comes to the front: sends what was listened to offline,
    /// then looks for new books and episodes. Offline, both simply wait for the next time.
    func refresh() async {
        await outbox.flush(client: client, deviceID: deviceID)
        guard let progress = await syncQueue() else { return }
        outbox.remember(progress, for: downloads.keys)
        try? await inbox.refresh(client: client, queue: queue, progress: progress)
    }

    /// Brings the Queue in line with the server, which owns progress and what exists: what the
    /// server no longer has leaves the Queue and the Inbox, what is finished leaves, and what is
    /// in progress (started here or anywhere else) is in the Queue. Returns the server's
    /// progress, or nil when it can't be reached.
    @discardableResult
    func syncQueue() async -> [ProgressKey: MediaProgress]? {
        await player.reopenQueued()
        guard let progress = try? await client.mediaProgress() else { return nil }
        await dropRemoved()
        queue.removeFinished(progress.filter { $0.key != player.currentKey && !player.reopening.contains($0.key) })
        let missing = Set(progress.values.filter(\.isInProgress).map(\.key)).filter { !queue.contains($0) }
        // The server's list is cut at `limit`, newest first; every unfinished record covers it.
        if !missing.isEmpty, let items = try? await client.itemsInProgress(limit: progress.values.count { !$0.isFinished }) {
            let arrivals = items.map { MediaEntry(item: $0, episode: $0.recentEpisode) }.filter { missing.contains($0.id) }
            queue.add(inProgress: arrivals, playing: player.currentKey)
        }
        return progress
    }

    /// Asks the server about every entry of the Queue and the Inbox at once. One it no longer has
    /// leaves both; one it can't answer for stays.
    private func dropRemoved() async {
        let client = self.client
        let removed = await withTaskGroup(of: ProgressKey?.self) { group in
            for key in Set(queue.entries.map(\.id) + inbox.entries.map(\.id)) {
                group.addTask { (try? await client.exists(key)) == false ? key : nil }
            }
            var removed: [ProgressKey] = []
            for await key in group {
                if let key { removed.append(key) }
            }
            return removed
        }
        for key in removed {
            await player.drop(key)
        }
    }

    private func keepQueueDownloaded() {
        downloads.keepDownloaded(queue.entries, playing: player.currentKey)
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

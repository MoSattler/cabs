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
    let nextInSerial: NextInSerial
    let unsubscriber: Unsubscriber
    let abilities: AbilityStore
    /// A stable id for this install, so the server sees one device across launches.
    let deviceID: String
    /// The refresh and the sync under way. One asked for meanwhile waits for it instead of
    /// asking the server again.
    private var refreshing: Task<Void, Never>?
    private var syncing: Task<[ProgressKey: MediaProgress]?, Never>?

    init(client: APIClient, storage: Storage) {
        self.client = client
        let userID = client.userID
        let support = URL.applicationSupportDirectory.appending(path: "Cabs", directoryHint: .isDirectory)
        func file(_ name: String) -> URL? {
            storage == .device ? support.appending(path: "\(name)-\(userID).json") : nil
        }
        deviceID = Self.storedDeviceID()
        abilities = AbilityStore(fileURL: file("abilities"))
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
        nextInSerial = NextInSerial(client: client, player: player, feeds: feeds, fetcher: fetcher, account: abilities)
        unsubscriber = Unsubscriber(client: client, inbox: inbox, player: player, fetcher: fetcher)
        // An episode the server was fetching is there: into the Inbox, without being asked. A
        // refresh under way may have looked before it arrived, so this one looks again after it.
        fetcher.onArrival = { [weak self] in
            await self?.refreshing?.value
            await self?.refresh()
        }
        // Everything in the Queue is on the device, as in Castro.
        queue.onChange = { [weak self] in self?.keepQueueDownloaded() }
        // What the server no longer has leaves the Inbox too.
        player.onDrop = { [weak self] in self?.inbox.remove($0) }
        // A serial goes on: the episode after one finished in the Queue joins it.
        player.onFinish = { [weak self] finished in
            Task { await self?.nextInSerial.queue(after: finished) }
        }
        keepQueueDownloaded()
    }

    /// On launch and whenever the app comes to the front: sends what was listened to offline,
    /// then looks for new books and episodes. Offline, both simply wait for the next time.
    func refresh() async {
        // Alongside the rest, which doesn't depend on it.
        Task { await abilities.refresh(client: client) }
        if let refreshing { return await refreshing.value }
        let run = Task {
            defer { refreshing = nil }
            await outbox.flush(client: client, deviceID: deviceID)
            guard let progress = await syncQueue() else { return }
            try? await inbox.refresh(client: client, queue: queue, progress: progress)
        }
        refreshing = run
        await run.value
    }

    /// Brings the Queue in line with the server, which owns progress and what exists: what the
    /// server no longer has leaves the Queue and the Inbox, the rest takes over its titles, covers
    /// and chapters, what is finished or was removed elsewhere leaves, and what is in progress
    /// (started here or anywhere else) is in the Queue.
    /// What is paused in the player catches up with it too. Returns the server's progress, or nil
    /// when it can't be reached.
    @discardableResult
    func syncQueue() async -> [ProgressKey: MediaProgress]? {
        if let syncing { return await syncing.value }
        let run = Task { () -> [ProgressKey: MediaProgress]? in
            defer { syncing = nil }
            await player.reopenQueued()
            await player.catchUp()?.value
            guard let progress = try? await outbox.refresh(client: client) else { return nil }
            await refreshEntries()
            // What was played or queued here is newer than that, until the server has heard of it.
            queue.removePutAway(progress.filter { key, _ in
                key != player.currentKey && key != player.loadingKey && !player.reopening.contains(key) && outbox.pending[key] == nil
            })
            let missing = Set(progress.values.filter(\.isInProgress).map(\.key)).filter { !queue.contains($0) }
            // The server's list is cut at `limit`, newest first; every unfinished record covers it.
            if !missing.isEmpty, let items = try? await client.itemsInProgress(limit: progress.values.count { !$0.isFinished }) {
                let arrivals = items.map { MediaEntry(item: $0, episode: $0.recentEpisode) }.filter { missing.contains($0.id) }
                queue.add(inProgress: arrivals, playing: player.currentKey)
            }
            return progress
        }
        syncing = run
        return await run.value
    }

    /// Asks the server about every entry of the Queue and the Inbox at once. One it no longer has
    /// leaves both, the others take over what it says. One it can't answer for stays as it is.
    private func refreshEntries() async {
        let client = self.client
        let entries = Dictionary((queue.entries + inbox.entries).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // An episode's answer says nothing about its show. The list of the show's library does,
        // without every show's episodes.
        let libraries = Set(entries.values.filter { $0.episode != nil }.map(\.item.libraryId))
        async let listed = {
            var shows: [String: LibraryItem] = [:]
            for library in libraries {
                for show in (try? await client.allItems(in: library)) ?? [] { shows[show.id] = show }
            }
            return shows
        }()
        let answers = await withTaskGroup(of: (MediaEntry, APIClient.Found?).self) { group in
            for (key, entry) in entries {
                group.addTask { (entry, try? await client.find(key)) }
            }
            var answers: [(MediaEntry, APIClient.Found?)] = []
            for await answer in group { answers.append(answer) }
            return answers
        }
        let shows = await listed
        var details: [ProgressKey: MediaDetails] = [:]
        for (entry, answer) in answers {
            switch answer {
            case .nothing: await player.drop(entry.id)
            case .book(let book): details[entry.id] = MediaDetails(item: book, episode: nil)
            case .episode(let episode): details[entry.id] = MediaDetails(item: shows[entry.item.id] ?? entry.item, episode: episode)
            case nil: break
            }
        }
        queue.update(details)
        inbox.update(details)
        downloads.update(details)
        player.update(details)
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

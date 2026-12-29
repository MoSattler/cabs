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
    /// How long nothing has to change until a change counts as done: here, before the server hears
    /// of it, and in the server's playlists, while another device is writing.
    var pause: Duration = .seconds(2)
    private var pausing: Task<Void, Never>?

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
        // Everything in the Queue is on the device, as in Castro, and on the server.
        queue.onChange = { [weak self] in
            self?.keepQueueDownloaded()
            self?.sendQueueAfterPause()
        }
        // What the server no longer has leaves the Inbox too.
        player.onDrop = { [weak self] in self?.inbox.remove($0) }
        // A serial goes on: the episode after one finished in the Queue joins it.
        player.onFinish = { [weak self] finished in
            Task { await self?.nextInSerial.queue(after: finished) }
        }
        keepQueueDownloaded()
    }

    /// On launch and whenever the app comes to the front: brings the Queue in line with the server,
    /// then looks for new books and episodes. Offline, both simply wait for the next time.
    func refresh() async {
        // Alongside the rest, which doesn't depend on it.
        Task { await abilities.refresh(client: client) }
        if let refreshing { return await refreshing.value }
        let run = Task {
            defer { refreshing = nil }
            guard let progress = await syncQueue() else { return }
            await refreshEntries(inbox.entries)
            try? await inbox.refresh(client: client, queue: queue, progress: progress)
        }
        refreshing = run
        await run.value
    }

    /// Makes the Queue the same here and on the server, where the account's other devices find it:
    /// reads it there, puts what was changed here on top, and writes back what is different. What
    /// is finished or was removed elsewhere leaves, and what is in progress (started here or
    /// anywhere else) is in the Queue. If the server has something else by then than what was read,
    /// all of it starts over. What can't be sent waits for the next time.
    /// What is paused in the player catches up with the server too. Returns the server's progress,
    /// or nil when it can't be reached.
    @discardableResult
    func syncQueue() async -> [ProgressKey: MediaProgress]? {
        if let syncing { return await syncing.value }
        let run = Task { () -> [ProgressKey: MediaProgress]? in
            defer { syncing = nil }
            var progress: [ProgressKey: MediaProgress]?, hasPaused = false, isRefused = false
            do {
                for _ in 1...3 {
                    // The server hears what was listened to and queued again before it hears of the
                    // Queue, and is asked for them the other way round. So nobody takes something
                    // off the Queue as finished that was just put back in it.
                    await outbox.flush(client: client, deviceID: deviceID)
                    await player.reopenQueued()
                    await player.catchUp()?.value
                    let server = try await ServerQueue(from: client, known: queue.playlists)
                    let listened = try await outbox.refresh(client: client)
                    progress = listened
                    if !server.addsUp, !hasPaused {
                        hasPaused = true
                        try await Task.sleep(for: pause)
                        continue
                    }
                    // It may be gone from the server.
                    if isRefused { await refreshEntries(queue.entries.filter { !server.contains($0.id) }) }
                    let arrivals = await arrivals(listened, server)
                    // Taken off here, what is in progress would come back.
                    var told: Set<ProgressKey> = []
                    while let left = listened.values.first(where: { $0.isInProgress && queue.isTakenOff($0.key) && !told.contains($0.key) }) {
                        try await client.removeFromContinueListening(progressID: left.id)
                        told.insert(left.key)
                    }
                    let merged = merge(server, progress: listened, arrivals: arrivals)
                    await player.reopenQueued()
                    if try await server.write(merged, with: client) {
                        queue.take(queue.entries, synced: merged.map(\.id), playlists: queue.playlists)
                        break
                    }
                    isRefused = true
                }
            } catch CabsError.network {
                // No connection, say.
            } catch {
                // The server is there, but not with the Queue. The Inbox can do without it.
                if progress == nil { progress = try? await outbox.refresh(client: client) }
            }
            return progress
        }
        syncing = run
        return await run.value
    }

    /// What is in progress, but not in the Queue here or on the server.
    private func arrivals(_ progress: [ProgressKey: MediaProgress], _ server: ServerQueue) async -> [MediaEntry] {
        let missing = Set(progress.values.filter(\.isInProgress).map(\.key)).filter { !queue.contains($0) && !queue.isTakenOff($0) && !server.contains($0) }
        // The server's list is cut at `limit`, newest first; every unfinished record covers it.
        guard !missing.isEmpty, let items = try? await client.itemsInProgress(limit: progress.values.count { !$0.isFinished }) else { return [] }
        return items.map { MediaEntry(item: $0, episode: $0.recentEpisode) }.filter { missing.contains($0.id) }
    }

    /// Puts the server's Queue and what was changed here together. The Queue is that from then on,
    /// with the titles, covers and chapters the server has now. Nothing in here waits, so nothing
    /// can change meanwhile.
    private func merge(_ server: ServerQueue, progress: [ProgressKey: MediaProgress], arrivals: [MediaEntry]) -> [MediaEntry] {
        let here = queue.entries.map(\.id), there = server.keys(last: queue.synced ?? []), details = server.details
        var keys = here.rebased(from: queue.synced, onto: there, playing: player.loadingKey ?? (player.isPlaying ? player.currentKey : nil))
        // What was played or queued here is newer than that, until the server has heard of it.
        keys.removeAll {
            progress[$0]?.isPutAway == true && $0 != player.currentKey && $0 != player.loadingKey && !player.reopening.contains($0) && outbox.pending[$0] == nil
        }
        // What is in progress joins at the top, the latest first, below what is loaded in the player.
        let started = progress.values.filter { $0.isInProgress && !keys.contains($0.key) && !queue.isTakenOff($0.key) }
            .sorted { ($0.lastUpdate ?? 0) > ($1.lastUpdate ?? 0) }.map(\.key)
        keys.insert(contentsOf: started, at: !keys.isEmpty && keys.first == player.currentKey ? 1 : 0)

        let known = Dictionary((queue.entries + arrivals).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let merged = keys.compactMap { details[$0]?.entry ?? known[$0] }
        queue.take(merged, synced: there, playlists: server.known)
        downloads.update(details)
        player.update(details)
        if merged.map(\.id) != here {
            keepQueueDownloaded()
            player.followQueue(from: here)
        }
        return merged
    }

    /// Every answer about a playlist holds all of it, so changes made in a row go out together.
    private func sendQueueAfterPause() {
        pausing?.cancel()
        pausing = Task {
            guard (try? await Task.sleep(for: pause)) != nil else { return }
            await sendQueue()
        }
    }

    /// Tells the server what was changed in the Queue here, unless it knows.
    func sendQueue() async {
        await syncing?.value // it may have begun before the change
        if queue.hasNews { await syncQueue() }
    }

    /// Asks the server about `entries`. One it no longer has leaves the Queue and the Inbox, the
    /// others take over what it says. One it can't answer for stays as it is.
    private func refreshEntries(_ entries: [MediaEntry]) async {
        let client = self.client
        // An episode's answer says nothing about its show. The list of the show's library does,
        // without every show's episodes.
        let libraries = Set(entries.filter { $0.episode != nil }.map(\.item.libraryId))
        async let listed = {
            var shows: [String: LibraryItem] = [:]
            for library in libraries {
                for show in (try? await client.allItems(in: library)) ?? [] { shows[show.id] = show }
            }
            return shows
        }()
        let answers = await withTaskGroup(of: (MediaEntry, APIClient.Found?).self) { group in
            for entry in entries {
                group.addTask { (entry, try? await client.find(entry.id)) }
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

    /// Saves the position and the Queue, and stops playback and transfers (sign-out, or the session
    /// expired).
    func end() async {
        await player.stop()
        pausing?.cancel()
        await sendQueue()
        downloads.stop()
    }

    static func storedDeviceID() -> String {
        if let id = UserDefaults.standard.string(forKey: "deviceID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "deviceID")
        return id
    }
}

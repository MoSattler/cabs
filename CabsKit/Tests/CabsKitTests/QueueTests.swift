import Foundation
import Testing
@testable import CabsKit

@MainActor
@Suite struct QueueStoreTests {
    let books = try! Fixture.decode(ItemsPage.self, "items-page").results // Pride, Study, Moby, Frankenstein
    let podcast = try! Fixture.decode(LibraryItem.self, "podcast-expanded")

    private func titles(_ queue: QueueStore) -> [String] { queue.entries.map(\.title) }

    @Test func playNextAndLast() {
        let queue = QueueStore(fileURL: nil)
        queue.add(books[0], at: .last)
        queue.add(books[1], at: .last)
        queue.add(books[2], at: .next) // nothing loaded: goes to the top
        #expect(titles(queue) == ["Moby-Dick", "Pride and Prejudice", "A Study in Scarlet"])

        let playing = queue.entries[0].id
        queue.add(books[3], at: .next, playing: playing) // right after what's playing
        #expect(titles(queue) == ["Moby-Dick", "Frankenstein", "Pride and Prejudice", "A Study in Scarlet"])
    }

    @Test func addingAgainMovesInsteadOfDuplicating() {
        let queue = QueueStore(fileURL: nil)
        queue.add(books[0], at: .last)
        queue.add(books[1], at: .last)
        queue.add(books[0], at: .last)
        #expect(titles(queue) == ["A Study in Scarlet", "Pride and Prejudice"])
    }

    @Test func episodesAreSeparateEntries() throws {
        let queue = QueueStore(fileURL: nil)
        let episodes = try #require(podcast.media.episodes)
        queue.add(podcast, episode: episodes[0], at: .last)
        queue.add(podcast, episode: episodes[1], at: .last)
        #expect(queue.entries.count == 2)
        #expect(queue.contains(podcast, episode: episodes[1]))
        #expect(!queue.contains(podcast))
        #expect(queue.entries[0].subtitle == "Signal and Noise")
        #expect(queue.entries[0].item.media.episodes == nil, "stored without the episode list")
    }

    @Test func moveAndRemove() {
        let queue = QueueStore(fileURL: nil)
        for book in books { queue.add(book, at: .last) }
        queue.move(fromOffsets: [3], toOffset: 0)
        #expect(titles(queue).first == "Frankenstein")
        queue.remove(queue.entries[0].id)
        queue.remove(queue.entries[0].id)
        #expect(titles(queue) == ["A Study in Scarlet", "Moby-Dick"])
    }

    /// Queuing a book heard to the end starts it over, so all of it is left, not "0s".
    @Test func timeLeftCountsSomethingFinishedAsStartingOver() throws {
        let entry = MediaEntry(item: books[0], episode: nil) // 135 s
        let outbox = ProgressOutbox(fileURL: nil)
        func remaining(after saved: MediaProgress?) -> Double? {
            outbox.remember(saved.map { [$0.key: $0] } ?? [:])
            return entry.remaining(from: outbox.startPosition(for: entry.id))
        }
        let finished = try Fixture.progress(itemID: books[0].id, duration: 135, currentTime: 135, isFinished: true)
        #expect(remaining(after: finished) == 135)
        let halfway = try Fixture.progress(itemID: books[0].id, duration: 135, currentTime: 35, isFinished: false)
        #expect(remaining(after: halfway) == 100)
        // Marked finished without being heard: the server records no length.
        let unheard = try Fixture.progress(itemID: books[0].id, duration: 0, currentTime: 0, isFinished: true)
        #expect(remaining(after: unheard) == 135)
        #expect(remaining(after: nil) == 135)
    }

    @Test func tellsWhenItChanges() {
        let queue = QueueStore(fileURL: nil)
        var changes = 0
        queue.onChange = { changes += 1 }
        queue.add(books[0], at: .last)
        queue.add(books[1], at: .last)
        queue.move(fromOffsets: [1], toOffset: 0)
        queue.remove(queue.entries[0].id)
        #expect(changes == 4)
    }

    @Test func persistsAcrossLaunches() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "cabs-queue-\(UUID().uuidString)/queue.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        let queue = QueueStore(fileURL: file)
        queue.add(books[2], at: .last)
        queue.add(podcast, episode: podcast.media.episodes?.first, at: .last)

        let relaunched = QueueStore(fileURL: file)
        #expect(relaunched.entries == queue.entries)
        #expect(relaunched.entries.map(\.title) == ["Moby-Dick", "Ep. 87: Why Bridges Hum"])
        #expect(relaunched.hasNews, "the server hasn't heard of it")

        relaunched.take([relaunched.entries[1]], synced: queue.entries.map(\.id), playlists: ["library": "playlist"])
        let again = QueueStore(fileURL: file)
        #expect(titles(again) == ["Ep. 87: Why Bridges Hum"])
        #expect(again.isTakenOff(ProgressKey(itemID: books[2].id)) && again.hasNews)
        #expect(again.playlists == ["library": "playlist"])
    }

    /// Up to 1.10.5 the file had the entries alone.
    @Test func theQueueOfAnOlderVersionIsKept() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "cabs-queue-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let entries = [MediaEntry(item: books[2], episode: nil), MediaEntry(item: podcast, episode: podcast.media.episodes?.first)]
        try JSONEncoder().encode(entries).write(to: file)

        let queue = QueueStore(fileURL: file)
        #expect(queue.entries == entries)
        #expect(queue.synced == nil && queue.playlists.isEmpty)
        #expect(!queue.isTakenOff(entries[0].id) && queue.hasNews)
    }
}

extension Fixture {
    /// A progress record for `itemID` as the server sends it.
    static func progress(itemID: String, duration: Double, currentTime: Double, isFinished: Bool) throws -> MediaProgress {
        let fraction = isFinished ? 1 : (duration > 0 ? currentTime / duration : 0)
        let json = #"{"id":"progress-\#(itemID)","libraryItemId":"\#(itemID)","episodeId":null,"duration":\#(duration),"progress":\#(fraction),"currentTime":\#(currentTime),"isFinished":\#(isFinished)}"#
        return try JSONDecoder().decode(MediaProgress.self, from: Data(json.utf8))
    }
}

/// The server owns progress; the Queue follows it.
@MainActor
@Suite struct QueueSyncTests {
    let server = AccountServer()
    let books = Fixture.entries // Pride, Study, Moby, Frankenstein, and two episodes
    private var pride: ProgressKey { books[0].id }

    private func session(_ server: StubServer) -> Session {
        Session(client: APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport), storage: .temporary)
    }

    @Test func whatIsInProgressOnTheServerIsInTheQueue() async {
        server.change(pride) { $0.time = 25 }
        let stub = server.stub(), session = session(stub)
        #expect(session.queue.entries.isEmpty)

        let progress = await session.syncQueue()
        #expect(session.queue.entries.map(\.title) == ["Pride and Prejudice"])
        #expect(progress?.count == 1)

        // Already there: the server isn't asked for the list again.
        await session.syncQueue()
        let listRequests = stub.requests(to: "/api/me/items-in-progress")
        #expect(listRequests.count == 1)
        #expect(listRequests.first?.url?.query() == "limit=1")
    }

    @Test func removingFromTheQueueTellsTheServer() async throws {
        server.change(pride) { $0.time = 25 }
        let session = session(server.stub())
        await session.syncQueue()

        await session.player.removeFromQueue(pride).value
        #expect(session.queue.entries.isEmpty)
        #expect(server[pride]?.isHidden == true)
        #expect(server[pride]?.time == 25)

        // The server no longer counts it as in progress, so it stays out.
        await session.syncQueue()
        #expect(session.queue.entries.isEmpty)
    }

    @Test func markingAsPlayedTellsTheServerItIsFinished() async throws {
        server.change(pride) { $0.time = 25 }
        let session = session(server.stub())
        await session.syncQueue()

        await session.player.markPlayed(pride).value
        #expect(session.queue.entries.isEmpty)
        #expect(server[pride]?.isFinished == true)
    }

    /// Something heard to the end can be queued again. The server is told it is unfinished,
    /// and until it knows, a sync leaves it in the Queue although the server calls it finished.
    @Test func queuingSomethingPlayedAgainTellsTheServer() async throws {
        server.change(pride) { $0.time = 60; $0.isFinished = true }
        let down = Flag()
        let session = session(server.stub { down.isSet && $0.url?.path().hasPrefix("/api/me/progress") == true ? .request : nil })

        // The server can't be reached: the entry waits in the Queue.
        down.set()
        await session.player.enqueue(books[0], at: .last).value
        await session.syncQueue()
        #expect(session.queue.contains(pride))
        #expect(session.player.reopening == [pride])

        // The next sync tells it, and from then on the server's word counts again.
        down.clear()
        await session.syncQueue()
        #expect(server[pride]?.isFinished == false)
        #expect(session.queue.contains(pride))
        #expect(session.player.reopening.isEmpty)
    }

    /// Queuing what was never finished changes nothing on the server.
    @Test func queuingSomethingUnfinishedLeavesTheServerAlone() async throws {
        let stub = server.stub(), session = session(stub)

        await session.player.enqueue(books[2], at: .last).value
        #expect(session.queue.contains(books[2].id))
        #expect(session.player.reopening.isEmpty)
        #expect(stub.requests.allSatisfy { $0.httpMethod != "PATCH" })
    }

    /// A sync or refresh asked for while one runs waits for it instead of asking the server
    /// again; the next one, once it is done, asks again.
    @Test func overlappingRefreshesShareOneRun() async throws {
        let stub = server.stub(), session = session(stub)

        async let first = session.syncQueue()
        async let second = session.syncQueue()
        let (a, b) = await (first, second)
        #expect(a != nil && a == b)
        #expect(stub.requests(to: "/api/me").count == 1)

        async let third: Void = session.refresh()
        async let fourth: Void = session.refresh()
        _ = await (third, fourth)
        #expect(stub.requests(to: "/api/me").count == 2)
        #expect(stub.requests(to: "/api/libraries").count == 3, "for the Queue twice, for the Inbox once")
    }

    /// Episodes that arrive on the server while a refresh runs are looked for again after it: the
    /// running one may have looked at the Inbox before they were there.
    @Test func anArrivalDuringARefreshLooksAgain() async throws {
        let server = StubServer { request in
            switch request.url!.path() {
            case "/api/me": return (200, try Fixture.data("me"))
            case "/api/libraries":
                try await Task.sleep(for: .milliseconds(100))
                return (200, StubServer.json(["libraries": []]))
            default: return (404, Data())
            }
        }
        let session = session(server)

        async let first: Void = session.refresh()
        while server.requests(to: "/api/libraries").count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        await session.fetcher.onArrival?()
        #expect(server.requests(to: "/api/libraries").count == 4, "each time for the Queue, and then for the Inbox")
        await first
    }

    /// The server owns what exists: what it no longer has leaves the Queue and the Inbox.
    @Test func whatTheServerNoLongerHasLeaves() async throws {
        let session = session(server.stub())
        for entry in [books[2], books[5]] { session.queue.add(entry.item, episode: entry.episode, at: .last) }
        session.inbox.file([], progress: [:], queue: session.queue)
        session.inbox.file([(books[4], 1)], progress: [:], queue: session.queue)
        #expect(session.inbox.entries.count == 1)

        server.lose(books[2].id)
        server.lose(books[4].id)
        await session.refresh()
        #expect(session.queue.entries.map(\.title) == [books[5].title])
        #expect(session.inbox.entries.isEmpty)
    }

    /// Playing something the server no longer has takes it off the Queue and the Inbox without a
    /// word, wherever it was played from. A book that is still there says why it can't play.
    @Test func playingWhatTheServerNoLongerHasDropsIt() async throws {
        let books = try Fixture.decode(ItemsPage.self, "items-page").results
        let study = books[1], moby = books[2]
        let server = StubServer { request in
            request.httpMethod == "GET" && request.url!.path() == "/api/items/\(study.id)" ? (200, Data()) : (404, Data())
        }
        let session = session(server)
        session.inbox.file([], progress: [:], queue: session.queue)
        session.inbox.file([(MediaEntry(item: moby, episode: nil), 1)], progress: [:], queue: session.queue)

        await session.player.play(moby)
        #expect(session.player.errorMessage == nil)
        #expect(session.queue.entries.isEmpty)
        #expect(session.inbox.entries.isEmpty)

        await session.player.play(study)
        #expect(session.player.errorMessage != nil)
        #expect(session.queue.entries.map(\.title) == ["A Study in Scarlet"])
    }

    /// Each action is offered by what the server allows it for, not by the account's type alone.
    @Test func abilitiesAreWhatTheServerAllows() async throws {
        let server = StubServer { _ in
            (200, StubServer.json(["user": ["type": "user", "permissions": ["update": false, "delete": true]]]))
        }
        let abilities = try await session(server).client.abilities()
        #expect(abilities == APIClient.Abilities(isAdmin: false, canUpdate: false, canDelete: true))
    }

    /// Unsubscribing removes the podcast on the server, with its files only if asked, and then
    /// takes its episodes off this device. A refusal changes nothing.
    @Test(arguments: [(true, "hard=1"), (false, nil)])
    func unsubscribingRemovesThePodcastHereAndThere(deletingFiles: Bool, query: String?) async throws {
        let show = try Fixture.decode(LibraryItem.self, "podcast-expanded")
        let episodes = try #require(show.media.episodes)
        let moby = try Fixture.decode(ItemsPage.self, "items-page").results[2]
        let refusing = Flag()
        refusing.set()
        let allowed = Flag()
        let server = StubServer { request in
            request.httpMethod == "DELETE" && !allowed.isSet ? (403, Data()) : (200, Data())
        }
        let session = session(server)
        session.queue.add(moby, at: .last)
        session.queue.add(show, episode: episodes[1], at: .last)
        session.inbox.file([], progress: [:], queue: session.queue)
        session.inbox.file([(MediaEntry(item: show, episode: episodes[0]), 1)], progress: [:], queue: session.queue)

        await #expect(throws: CabsError.self) { try await session.unsubscriber.unsubscribe(show.id, deletingFiles: deletingFiles) }
        #expect(session.queue.entries.count == 2)
        #expect(session.inbox.entries.count == 1)
        #expect(session.unsubscriber.removed.isEmpty)

        allowed.set()
        try await session.unsubscriber.unsubscribe(show.id, deletingFiles: deletingFiles)
        #expect(session.queue.entries.map(\.title) == [moby.title])
        #expect(session.inbox.entries.isEmpty)
        #expect(session.unsubscriber.removed == [show.id])
        let sent = server.requests(to: "/api/items/\(show.id)").filter { $0.httpMethod == "DELETE" }
        #expect(sent.count == 2)
        #expect(sent.last?.url?.query() == query)
    }

    @Test func removingSomethingNeverStartedNeedsNoServer() async throws {
        let stub = server.stub(), session = session(stub)
        session.queue.add(books[2].item, at: .last)

        await session.player.removeFromQueue(books[2].id).value
        #expect(session.queue.entries.isEmpty)
        #expect(stub.requests.allSatisfy { $0.url?.path().hasSuffix("/remove-from-continue-listening") == false })
    }
}

extension LiveServerTests {
    /// What is in progress on the server shows up in the Queue; removing it there is told to
    /// the server, so it stays out, on another device too, until it is queued or listened to again.
    @MainActor
    @Test func theQueueFollowsWhatIsInProgress() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let books = try #require(try await client.libraries().first { $0.mediaType == .book })
        let frankenstein = try #require(try await client.allItems(in: books.id).first { $0.title == "Frankenstein" })
        let key = ProgressKey(itemID: frankenstein.id)
        try await client.setProgress(itemID: frankenstein.id, currentTime: 20, duration: 60)
        try await client.removeQueue()

        let session = Session(client: client, storage: .temporary), other = Session(client: client, storage: .temporary)
        await session.syncQueue()
        await other.syncQueue()
        #expect(session.queue.contains(key), "started elsewhere: in the Queue")

        await session.player.removeFromQueue(key).value
        #expect(try await client.mediaProgress()[key]?.hideFromContinueListening == true)
        await session.syncQueue()
        await other.syncQueue()
        #expect(!session.queue.contains(key), "removed: stays out")
        #expect(!other.queue.contains(key), "removed elsewhere: leaves")

        await other.player.enqueue(MediaEntry(item: frankenstein, episode: nil), at: .last).value
        #expect(try await client.mediaProgress(of: key)?.currentTime == 20)
        await session.syncQueue()
        #expect(session.queue.contains(key), "queued again elsewhere: back")
        await session.player.removeFromQueue(key).value
        await session.sendQueue()

        try await client.setProgress(itemID: frankenstein.id, currentTime: 25, duration: 60)
        await session.syncQueue()
        #expect(session.queue.contains(key), "listened to again: back")
        await session.player.removeFromQueue(key).value
        for device in [session, other] { await device.end() }
        try await client.removeQueue()
    }

    /// Books and episodes mixed, and changed on one device after the other.
    @MainActor
    @Test func theQueueIsTheSameOnTwoDevices() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        try await client.removeQueue()
        var books: [MediaEntry] = [], episodes: [MediaEntry] = []
        for library in try await client.libraries() {
            for item in try await client.allItems(in: library.id) {
                if library.mediaType == .book { books.append(MediaEntry(item: item, episode: nil)) }
                episodes += try await library.mediaType == .podcast ? client.item(item.id).media.episodes?.map { MediaEntry(item: item, episode: $0) } ?? [] : []
            }
        }
        // Nothing is in progress, so the Queue is what is put in it.
        for progress in try await client.mediaProgress().values where progress.isInProgress { try await client.removeFromContinueListening(progressID: progress.id) }
        let phone = Session(client: client, storage: .temporary), mac = Session(client: client, storage: .temporary)

        for entry in [episodes[0], episodes[1], books[0], episodes[2]] { await phone.player.enqueue(entry, at: .last).value }
        await phone.sendQueue()
        await mac.syncQueue()
        #expect(mac.queue.entries.map(\.id) == [episodes[0], episodes[1], books[0], episodes[2]].map(\.id))

        await mac.player.enqueue(books[1], at: .next).value
        mac.queue.move(fromOffsets: [3], toOffset: 0)
        await mac.player.removeFromQueue(episodes[1].id).value
        await mac.sendQueue()
        await phone.syncQueue()
        #expect(phone.queue.entries.map(\.id) == [books[0], books[1], episodes[0], episodes[2]].map(\.id))
        #expect(!phone.queue.hasNews && !mac.queue.hasNews)
        let read = try await ServerQueue(from: client, known: [:])
        #expect(read.addsUp && read.keys(last: []) == phone.queue.entries.map(\.id))

        // As it was: no playlists, once the Queue is empty.
        for entry in phone.queue.entries { phone.queue.remove(entry.id) }
        await phone.sendQueue()
        await mac.syncQueue()
        #expect(mac.queue.entries.isEmpty)
        #expect(try await ServerQueue(from: client, known: [:]).libraries.allSatisfy(\.playlists.isEmpty))
        for device in [phone, mac] { await device.end() }
    }

    /// The server says which books and episodes it no longer has.
    @Test func theServerSaysWhatIsGone() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let podcasts = try #require(try await client.libraries().first { $0.mediaType == .podcast })
        let show = try #require(try await client.allItems(in: podcasts.id).first { $0.title == "Field Notes Radio" })
        let episode = try #require(try await client.item(show.id).media.episodes?.first)

        #expect(try await client.find(ProgressKey(itemID: show.id)) != .nothing)
        #expect(try await client.find(ProgressKey(itemID: show.id, episodeID: episode.id)) != .nothing)
        #expect(try await client.find(ProgressKey(itemID: show.id, episodeID: "ep_gone")) == .nothing)
        #expect(try await client.find(ProgressKey(itemID: "li_gone")) == .nothing)
        #expect(try await client.find(ProgressKey(itemID: "li_gone", episodeID: episode.id)) == .nothing)
    }

    /// An episode heard to the end goes back in the Queue: the server then has it unfinished
    /// and at its start, so the next sync keeps it there.
    @MainActor
    @Test func aPlayedEpisodeCanBeQueuedAgain() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let podcasts = try #require(try await client.libraries().first { $0.mediaType == .podcast })
        let show = try #require(try await client.allItems(in: podcasts.id).first { $0.title == "Field Notes Radio" })
        let oldest = try #require(try await client.item(show.id).media.episodes?.min { ($0.publishedAt ?? 0) < ($1.publishedAt ?? 0) })
        let entry = MediaEntry(item: show, episode: oldest)
        try await client.markFinished(entry.id)
        try await client.removeQueue()

        let session = Session(client: client, storage: .temporary)
        await session.player.enqueue(entry, at: .last).value
        let progress = try #require(try await client.mediaProgress()[entry.id])
        #expect(!progress.isFinished)
        #expect(progress.currentTime == 0)
        await session.syncQueue()
        #expect(session.queue.contains(entry.id))

        // As it was: played.
        await session.player.markPlayed(entry.id).value
        await session.end()
        try await client.removeQueue()
    }

    /// The Queue and nothing else is kept on the device: entering the Queue downloads, leaving it
    /// removes the download, and a download of something outside the Queue goes at the next
    /// change. A format that can only be streamed is left alone.
    @MainActor
    @Test func theQueueIsKeptDownloaded() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let books = try #require(try await client.libraries().first { $0.mediaType == .book })
        let items = try await client.allItems(in: books.id)
        let frankenstein = try #require(items.first { $0.title == "Frankenstein" })
        let moby = try #require(items.first { $0.title == "Moby-Dick" })
        let opus = try #require(items.first { $0.title == "The Time Machine" })
        let queued = ProgressKey(itemID: frankenstein.id), outside = ProgressKey(itemID: moby.id)
        try await client.removeQueue()

        let session = Session(client: client, storage: .temporary)
        try await session.downloads.download(moby)
        #expect(session.downloads.state(of: outside) != .none)
        session.queue.add(frankenstein, at: .last)
        session.queue.add(opus, at: .last)
        #expect(session.downloads.state(of: outside) == .none, "not in the Queue: not on the device")

        for _ in 0..<120 where session.downloads.state(of: queued) != .done { try await Task.sleep(for: .milliseconds(250)) }
        #expect(session.downloads.state(of: queued) == .done, "queued: downloaded without asking")
        #expect(session.downloads.state(of: ProgressKey(itemID: opus.id)) == .none, "only streams: left alone")

        session.queue.remove(queued)
        #expect(session.downloads.state(of: queued) == .none, "left the Queue: its download goes with it")
        await session.end()
        try await client.removeQueue()
    }

    /// Reordering the Queue so that another entry is first hands the player to that entry:
    /// playing if something was playing, paused if it was paused.
    @MainActor
    @Test func aNewFirstEntryTakesOverThePlayer() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let books = try #require(try await client.libraries().first { $0.mediaType == .book })
        let items = try await client.allItems(in: books.id)
        let moby = try #require(items.first { $0.title == "Moby-Dick" })
        let pride = try #require(items.first { $0.title == "Pride and Prejudice" })
        try await client.setProgress(itemID: moby.id, currentTime: 10, duration: 120)
        try await client.setProgress(itemID: pride.id, currentTime: 20, duration: 135)

        let queue = QueueStore(fileURL: nil)
        queue.add(pride, at: .last)
        let player = Player.forTests(client, queue: queue)
        player.avPlayer.isMuted = true

        // Nothing loaded: reordering starts nothing.
        await player.followQueueOrder()
        #expect(player.loaded == nil)

        await player.play(moby)
        #expect(queue.entries.map(\.title) == ["Moby-Dick", "Pride and Prejudice"])
        queue.move(fromOffsets: [1], toOffset: 0)
        await player.followQueueOrder()
        #expect(player.loaded?.key.itemID == pride.id)
        #expect(player.isPlaying, "something was playing: the new first entry plays")

        player.pause()
        queue.move(fromOffsets: [0], toOffset: 2)
        await player.followQueueOrder()
        #expect(player.loaded?.key.itemID == moby.id)
        #expect(!player.isPlaying, "it was paused: the new first entry is loaded, paused")
        await player.stop()
    }

    /// The end of one book starts the next one in the Queue, and the finished one leaves it.
    @MainActor
    @Test func finishingAdvancesTheQueue() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let books = try #require(try await client.libraries().first { $0.mediaType == .book })
        let items = try await client.items(in: books.id, page: 0, limit: 50).results
        let frankenstein = try #require(items.first { $0.title == "Frankenstein" })
        let study = try #require(items.first { $0.title == "A Study in Scarlet" })
        // Outside the server's "finished" window (the last 10 s), or it restarts the book from 0.
        try await client.setProgress(itemID: frankenstein.id, currentTime: 48, duration: 60)

        let queue = QueueStore(fileURL: nil)
        queue.add(study, at: .last)
        let player = Player.forTests(client, queue: queue)
        player.avPlayer.isMuted = true
        var finished: [ProgressKey] = []
        player.onFinish = { finished.append($0) }
        await player.play(frankenstein)
        player.setRate(2)
        #expect(queue.entries.map(\.title) == ["Frankenstein", "A Study in Scarlet"])

        for _ in 0..<60 where player.loaded?.key.itemID != study.id {
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(player.loaded?.key.itemID == study.id, "did not move on to the next item")
        #expect(queue.entries.map(\.title) == ["A Study in Scarlet"])
        #expect(finished == [ProgressKey(itemID: frankenstein.id)], "heard to its end in the Queue")
        try await Task.sleep(for: .seconds(1))
        #expect(player.isPlaying)
        await player.stop()

        let saved = try await client.mediaProgress()[ProgressKey(itemID: frankenstein.id)]
        #expect(saved?.isFinished == true)
    }
}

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

    @Test func moveRemoveAndFinished() {
        let queue = QueueStore(fileURL: nil)
        for book in books { queue.add(book, at: .last) }
        queue.move(fromOffsets: [3], toOffset: 0)
        #expect(titles(queue).first == "Frankenstein")
        queue.remove(queue.entries[0].id)
        queue.remove(queue.entries[0].id)
        #expect(titles(queue) == ["A Study in Scarlet", "Moby-Dick"])

        let finished = try! Fixture.decode(MediaProgress.self, "finished-progress", replacing: books[1].id)
        queue.removeFinished([finished.key: finished])
        #expect(titles(queue) == ["Moby-Dick"])
    }

    @Test func whatIsInProgressJoinsAtTheTop() {
        let queue = QueueStore(fileURL: nil)
        queue.add(books[0], at: .last) // loaded in the player
        queue.add(books[1], at: .last)
        let playing = queue.entries[0].id
        // Moby-Dick and Frankenstein are new here; A Study in Scarlet is already queued.
        let arrivals = [books[2], books[1], books[3]].map { MediaEntry(item: $0, episode: nil) }

        queue.add(inProgress: arrivals, playing: playing)
        #expect(titles(queue) == ["Pride and Prejudice", "Moby-Dick", "Frankenstein", "A Study in Scarlet"], "below what's playing, in the order given")
        queue.add(inProgress: arrivals, playing: playing)
        #expect(queue.entries.count == 4, "nothing twice")

        let idle = QueueStore(fileURL: nil)
        idle.add(books[0], at: .last)
        idle.add(inProgress: [MediaEntry(item: books[2], episode: nil)], playing: nil)
        #expect(titles(idle) == ["Moby-Dick", "Pride and Prejudice"], "nothing loaded: the top")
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
    }
}

extension Fixture {
    /// A finished-progress record for `itemID`.
    static func decode(_ type: MediaProgress.Type, _ name: String, replacing itemID: String) throws -> MediaProgress {
        let json = #"{"id":"progress-\#(itemID)","libraryItemId":"\#(itemID)","episodeId":null,"duration":50,"progress":1,"currentTime":50,"isFinished":true}"#
        return try JSONDecoder().decode(MediaProgress.self, from: Data(json.utf8))
    }
}

/// The server owns progress; the Queue follows it.
@MainActor
@Suite struct QueueSyncTests {
    /// An account 60 s into Pride and Prejudice (the "me" fixture). `hidden` is set once that
    /// book has been removed from Continue Listening.
    private func server(hidden: Flag = Flag()) -> StubServer {
        StubServer { request in
            switch request.url!.path() {
            case "/api/me":
                var me = try JSONSerialization.jsonObject(with: Fixture.data("me")) as! [String: Any]
                var progress = me["mediaProgress"] as! [[String: Any]]
                progress[0]["hideFromContinueListening"] = hidden.isSet
                me["mediaProgress"] = progress
                return (200, StubServer.json(me))
            case "/api/me/items-in-progress":
                let page = try JSONSerialization.jsonObject(with: Fixture.data("items-page")) as! [String: Any]
                return (200, StubServer.json(["libraryItems": [(page["results"] as! [[String: Any]])[0]]]))
            case let path where path.hasSuffix("/remove-from-continue-listening"):
                hidden.set()
                return (200, try Fixture.data("me"))
            default:
                return (404, Data())
            }
        }
    }

    private func session(_ server: StubServer) -> Session {
        Session(client: APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport), storage: .temporary)
    }

    @Test func whatIsInProgressOnTheServerIsInTheQueue() async {
        let server = server()
        let session = session(server)
        #expect(session.queue.entries.isEmpty)

        let progress = await session.syncQueue()
        #expect(session.queue.entries.map(\.title) == ["Pride and Prejudice"])
        #expect(progress?.count == 1)

        // Already there: the server isn't asked for the list again.
        await session.syncQueue()
        let listRequests = server.requests(to: "/api/me/items-in-progress")
        #expect(listRequests.count == 1)
        #expect(listRequests.first?.url?.query() == "limit=1")
    }

    @Test func removingFromTheQueueTellsTheServer() async throws {
        let server = server()
        let session = session(server)
        await session.syncQueue()
        let key = try #require(session.queue.entries.first?.id)
        let progressID = try #require(try Fixture.decode(MePayload.self, "me").mediaProgress.first?.id)

        await session.player.removeFromQueue(key).value
        #expect(session.queue.entries.isEmpty)
        #expect(server.requests(to: "/api/me/progress/\(progressID)/remove-from-continue-listening").count == 1)

        // The server no longer counts it as in progress, so it stays out.
        await session.syncQueue()
        #expect(session.queue.entries.isEmpty)
    }

    @Test func markingAsPlayedTellsTheServerItIsFinished() async throws {
        let server = server()
        let session = session(server)
        await session.syncQueue()
        let key = try #require(session.queue.entries.first?.id)

        await session.player.markPlayed(key).value
        #expect(session.queue.entries.isEmpty)
        let request = try #require(server.requests(to: "/api/me/progress/\(key.itemID)").first)
        #expect(request.httpMethod == "PATCH")
        #expect(request.jsonBody?["isFinished"] as? Bool == true)
    }

    @Test func removingSomethingNeverStartedNeedsNoServer() async throws {
        let server = server()
        let session = session(server)
        let moby = try Fixture.decode(ItemsPage.self, "items-page").results[2]
        session.queue.add(moby, at: .last)

        await session.player.removeFromQueue(ProgressKey(itemID: moby.id)).value
        #expect(session.queue.entries.isEmpty)
        #expect(server.requests.allSatisfy { $0.url?.path().hasSuffix("/remove-from-continue-listening") == false })
    }
}

extension LiveServerTests {
    /// What is in progress on the server shows up in the Queue; removing it there is told to
    /// the server, so it stays out until it is listened to again.
    @MainActor
    @Test func theQueueFollowsWhatIsInProgress() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let books = try #require(try await client.libraries().first { $0.mediaType == .book })
        let frankenstein = try #require(try await client.allItems(in: books.id).first { $0.title == "Frankenstein" })
        let key = ProgressKey(itemID: frankenstein.id)
        try await client.setProgress(itemID: frankenstein.id, currentTime: 20, duration: 60)

        let session = Session(client: client, storage: .temporary)
        await session.syncQueue()
        #expect(session.queue.contains(key), "started elsewhere: in the Queue")

        await session.player.removeFromQueue(key).value
        #expect(try await client.mediaProgress()[key]?.hideFromContinueListening == true)
        await session.syncQueue()
        #expect(!session.queue.contains(key), "removed: stays out")

        try await client.setProgress(itemID: frankenstein.id, currentTime: 25, duration: 60)
        await session.syncQueue()
        #expect(session.queue.contains(key), "listened to again: back")
        await session.player.removeFromQueue(key).value
    }

    /// Everything in the Queue is kept on the device: entering the Queue downloads, and leaving
    /// it removes that download. A download someone asked for stays; a format that can only be
    /// streamed is left alone.
    @MainActor
    @Test func theQueueIsKeptDownloaded() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let books = try #require(try await client.libraries().first { $0.mediaType == .book })
        let items = try await client.allItems(in: books.id)
        let frankenstein = try #require(items.first { $0.title == "Frankenstein" })
        let moby = try #require(items.first { $0.title == "Moby-Dick" })
        let opus = try #require(items.first { $0.title == "The Time Machine" })
        let queued = ProgressKey(itemID: frankenstein.id), asked = ProgressKey(itemID: moby.id)

        let session = Session(client: client, storage: .temporary)
        try await session.downloads.download(moby)
        session.queue.add(frankenstein, at: .last)
        session.queue.add(moby, at: .last)
        session.queue.add(opus, at: .last)

        for _ in 0..<120 where session.downloads.state(of: queued) != .done || session.downloads.state(of: asked) != .done {
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(session.downloads.state(of: queued) == .done, "queued: downloaded without asking")
        #expect(session.downloads.state(of: asked) == .done)
        #expect(session.downloads.state(of: ProgressKey(itemID: opus.id)) == .none, "only streams: left alone")

        session.queue.remove(queued)
        session.queue.remove(asked)
        #expect(session.downloads.state(of: queued) == .none, "left the Queue: its download goes with it")
        #expect(session.downloads.state(of: asked) == .done, "a download someone asked for stays")

        session.downloads.delete(asked)
        await session.end()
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
        await player.play(frankenstein)
        player.setRate(2)
        #expect(queue.entries.map(\.title) == ["Frankenstein", "A Study in Scarlet"])

        for _ in 0..<60 where player.loaded?.key.itemID != study.id {
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(player.loaded?.key.itemID == study.id, "did not move on to the next item")
        #expect(queue.entries.map(\.title) == ["A Study in Scarlet"])
        try await Task.sleep(for: .seconds(1))
        #expect(player.isPlaying)
        await player.stop()

        let saved = try await client.mediaProgress()[ProgressKey(itemID: frankenstein.id)]
        #expect(saved?.isFinished == true)
    }
}

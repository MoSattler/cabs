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
        queue.removePutAway([finished.key: finished])
        #expect(titles(queue) == ["Moby-Dick"])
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
    /// An account 60 s into Pride and Prejudice (the "me" fixture). `hidden` is set once that
    /// book has been removed from Continue Listening. Every book and episode is on the server
    /// except those with an id in `removed`.
    private func server(hidden: Flag = Flag(), removed: [String] = []) -> StubServer {
        StubServer { request in
            switch request.url!.path() {
            case let path where path.hasPrefix("/api/items/") || path.hasPrefix("/api/podcasts/"):
                return removed.contains { path.hasSuffix("/\($0)") } ? (404, Data()) : (200, Data())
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

    /// Something heard to the end can be queued again. The server is told it is unfinished,
    /// and until it knows, a sync leaves it in the Queue although the server calls it finished.
    @Test func queuingSomethingPlayedAgainTellsTheServer() async throws {
        let pride = try Fixture.decode(ItemsPage.self, "items-page").results[0]
        let key = ProgressKey(itemID: pride.id)
        let reopened = Flag(), down = Flag()
        let server = StubServer { request in
            var record = (try JSONSerialization.jsonObject(with: Fixture.data("me")) as! [String: Any])["mediaProgress"] as! [[String: Any]]
            record[0]["isFinished"] = !reopened.isSet
            switch (request.httpMethod ?? "GET", request.url!.path()) {
            case ("GET", "/api/me"): return (200, StubServer.json(["mediaProgress": record]))
            case ("GET", "/api/items/\(pride.id)"): return (200, Data())
            case (_, "/api/me/progress/\(pride.id)") where down.isSet: return (503, Data())
            case ("GET", "/api/me/progress/\(pride.id)"): return (200, StubServer.json(record[0]))
            case ("PATCH", "/api/me/progress/\(pride.id)"):
                reopened.set()
                return (200, Data())
            default: return (404, Data())
            }
        }
        let session = session(server)

        // The server can't be reached: the entry waits in the Queue.
        down.set()
        await session.player.enqueue(MediaEntry(item: pride, episode: nil), at: .last).value
        await session.syncQueue()
        #expect(session.queue.contains(key))
        #expect(session.player.reopening == [key])

        // The next sync tells it, and from then on the server's word counts again.
        down.clear()
        await session.syncQueue()
        let update = try #require(server.requests(to: "/api/me/progress/\(pride.id)").last)
        #expect(update.httpMethod == "PATCH")
        #expect(update.jsonBody?["isFinished"] as? Bool == false)
        #expect(session.queue.contains(key))
        #expect(session.player.reopening.isEmpty)
    }

    /// Queuing what was never finished changes nothing on the server.
    @Test func queuingSomethingUnfinishedLeavesTheServerAlone() async throws {
        let server = server()
        let session = session(server)
        let moby = try Fixture.decode(ItemsPage.self, "items-page").results[2]

        await session.player.enqueue(MediaEntry(item: moby, episode: nil), at: .last).value
        #expect(session.queue.contains(ProgressKey(itemID: moby.id)))
        #expect(session.player.reopening.isEmpty)
        #expect(server.requests.allSatisfy { $0.httpMethod != "PATCH" })
    }

    /// A sync or refresh asked for while one runs waits for it instead of asking the server
    /// again; the next one, once it is done, asks again.
    @Test func overlappingRefreshesShareOneRun() async throws {
        let moby = try Fixture.decode(ItemsPage.self, "items-page").results[2]
        let server = server()
        let session = session(server)
        session.queue.add(moby, at: .last)

        async let first = session.syncQueue()
        async let second = session.syncQueue()
        let (a, b) = await (first, second)
        #expect(a != nil && a == b)
        #expect(server.requests(to: "/api/me").count == 1)
        #expect(server.requests(to: "/api/items/\(moby.id)").count == 1)

        async let third: Void = session.refresh()
        async let fourth: Void = session.refresh()
        _ = await (third, fourth)
        #expect(server.requests(to: "/api/me").count == 2)
        #expect(server.requests(to: "/api/libraries").count == 1)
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
        while server.requests(to: "/api/libraries").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        await session.fetcher.onArrival?()
        #expect(server.requests(to: "/api/libraries").count == 2)
        await first
    }

    /// The server owns what exists: what it no longer has leaves the Queue and the Inbox.
    @Test func whatTheServerNoLongerHasLeaves() async throws {
        let moby = try Fixture.decode(ItemsPage.self, "items-page").results[2]
        let show = try Fixture.decode(LibraryItem.self, "podcast-expanded")
        let episodes = try #require(show.media.episodes)
        let server = server(removed: [moby.id, episodes[0].id])
        let session = session(server)
        session.queue.add(moby, at: .last)
        session.queue.add(show, episode: episodes[1], at: .last)
        session.inbox.file([], progress: [:], queue: session.queue)
        session.inbox.file([(MediaEntry(item: show, episode: episodes[0]), 1)], progress: [:], queue: session.queue)
        #expect(session.inbox.entries.count == 1)

        await session.syncQueue()
        #expect(session.queue.entries.map(\.title) == ["Pride and Prejudice", episodes[1].title])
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
    /// the server, so it stays out, on another device too, until it is queued or listened to again.
    @MainActor
    @Test func theQueueFollowsWhatIsInProgress() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let books = try #require(try await client.libraries().first { $0.mediaType == .book })
        let frankenstein = try #require(try await client.allItems(in: books.id).first { $0.title == "Frankenstein" })
        let key = ProgressKey(itemID: frankenstein.id)
        try await client.setProgress(itemID: frankenstein.id, currentTime: 20, duration: 60)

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

        try await client.setProgress(itemID: frankenstein.id, currentTime: 25, duration: 60)
        await session.syncQueue()
        #expect(session.queue.contains(key), "listened to again: back")
        await session.player.removeFromQueue(key).value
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

        let session = Session(client: client, storage: .temporary)
        await session.player.enqueue(entry, at: .last).value
        let progress = try #require(try await client.mediaProgress()[entry.id])
        #expect(!progress.isFinished)
        #expect(progress.currentTime == 0)
        await session.syncQueue()
        #expect(session.queue.contains(entry.id))

        // As it was: played.
        await session.player.markPlayed(entry.id).value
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

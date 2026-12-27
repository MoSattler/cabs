import Foundation
import Testing
@testable import CabsKit

@MainActor
@Suite struct InboxStoreTests {
    let books = try! Fixture.decode(ItemsPage.self, "items-page").results // Pride, Study, Moby, Frankenstein
    let show = try! Fixture.decode(LibraryItem.self, "podcast-expanded") // Signal and Noise, 2 episodes

    private func book(_ index: Int, at time: Double) -> (entry: MediaEntry, addedAt: Double) {
        (MediaEntry(item: books[index], episode: nil), time)
    }

    private func episode(_ index: Int, at time: Double) -> (entry: MediaEntry, addedAt: Double) {
        (MediaEntry(item: show, episode: show.media.episodes![index]), time)
    }

    private func titles(_ entries: [MediaEntry]) -> [String] { entries.map(\.title) }

    @Test func firstCheckOnlyRecordsWhereTheServerIs() {
        let shows = ShowSettingsStore(fileURL: nil)
        let inbox = InboxStore(fileURL: nil, shows: shows)
        let queue = QueueStore(fileURL: nil)
        inbox.file([book(0, at: 100), episode(0, at: 90)], progress: [:], queue: queue)
        #expect(inbox.entries.isEmpty)

        inbox.file([book(0, at: 100), book(1, at: 150)], progress: [:], queue: queue)
        #expect(titles(inbox.entries) == ["A Study in Scarlet"])
    }

    @Test func newArrivalsAreFiledByRoute() {
        let shows = ShowSettingsStore(fileURL: nil)
        let inbox = InboxStore(fileURL: nil, shows: shows)
        let queue = QueueStore(fileURL: nil)
        inbox.file([book(0, at: 100)], progress: [:], queue: queue)

        let started = try! JSONDecoder().decode(MediaProgress.self, from: Data(#"{"id":"p1","libraryItemId":"\#(books[2].id)","episodeId":null,"duration":120,"progress":0.1,"currentTime":12,"isFinished":false}"#.utf8))
        queue.add(books[3], at: .last)
        shows.update(show.id) { $0.route = .queue }
        inbox.file([
            book(1, at: 110),          // new book → Inbox
            book(2, at: 120),          // already started → skipped
            book(3, at: 130),          // already queued → skipped
            episode(0, at: 140),       // show routes to the Queue
            book(0, at: 100),          // old → ignored
        ], progress: [started.key: started], queue: queue)

        #expect(titles(inbox.entries) == ["A Study in Scarlet"])
        #expect(titles(queue.entries) == ["Frankenstein", "Ep. 87: Why Bridges Hum"])

        shows.update(show.id) { $0.route = .archive }
        inbox.file([episode(1, at: 200)], progress: [:], queue: queue)
        #expect(titles(inbox.entries) == ["A Study in Scarlet"])
        #expect(queue.entries.count == 2)

        shows.update(show.id) { $0.route = .inbox }
        inbox.file([episode(1, at: 200), book(2, at: 210)], progress: [:], queue: queue)
        #expect(titles(inbox.entries) == ["Moby-Dick", "A Study in Scarlet"], "200 was already seen; 210 is new")
    }

    @Test func newestIsOnTopAndStartedEntriesLeave() {
        let shows = ShowSettingsStore(fileURL: nil)
        let inbox = InboxStore(fileURL: nil, shows: shows)
        let queue = QueueStore(fileURL: nil)
        inbox.file([], progress: [:], queue: queue)
        inbox.file([book(1, at: 10), book(2, at: 30), episode(0, at: 20)], progress: [:], queue: queue)
        #expect(titles(inbox.entries) == ["Moby-Dick", "Ep. 87: Why Bridges Hum", "A Study in Scarlet"])

        let finished = try! JSONDecoder().decode(MediaProgress.self, from: Data(#"{"id":"p1","libraryItemId":"\#(books[2].id)","episodeId":null,"duration":120,"progress":1,"currentTime":120,"isFinished":true}"#.utf8))
        queue.add(books[1], at: .last)
        inbox.file([], progress: [finished.key: finished], queue: queue)
        #expect(titles(inbox.entries) == ["Ep. 87: Why Bridges Hum"])
    }

    /// On a podcast's page, an episode the server has can be marked as played, queued or not,
    /// unless it was heard to the end. One waiting in the Inbox can also be archived, as the
    /// Inbox does.
    @Test func whatTheServerHasCanBeMarkedPlayed() throws {
        let server = StubServer { _ in (404, Data()) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let player = Player.forTests(client)
        let inbox = InboxStore(fileURL: nil, shows: ShowSettingsStore(fileURL: nil))
        inbox.file([], progress: [:], queue: player.queue)
        inbox.file([episode(0, at: 10)], progress: [:], queue: player.queue)
        let waiting = try #require(inbox.entries.first)
        let other = MediaEntry(item: show, episode: show.media.episodes![1])

        #expect(EntryActions(entry: other, player: player, inbox: inbox).all.map(\.id) == ["Play", "Play Next", "Play Last", "Mark as Played"])
        player.outbox.note(other.id, currentTime: nil)
        #expect(EntryActions(entry: other, player: player, inbox: inbox).all.map(\.id) == ["Play", "Play Next", "Play Last"])
        player.queue.add(show, episode: other.episode, at: .last)
        #expect(EntryActions(entry: other, player: player, inbox: inbox).all.map(\.id) == ["Play", "Mark as Played", "Remove from Queue"])
        let actions = EntryActions(entry: waiting, player: player, inbox: inbox).all
        #expect(actions.map(\.id) == ["Play", "Play Next", "Play Last", "Mark as Played", "Archive"])

        actions.last?.run()
        #expect(inbox.entries.isEmpty)
        #expect(server.requests.isEmpty, "archiving stays on the device")
    }

    /// Marked as played outside the Queue, an episode waiting in the Inbox leaves it, and the
    /// server is told it is finished.
    @Test func markingPlayedOutsideTheQueueTellsTheServer() async throws {
        let server = StubServer { _ in (200, Data("{}".utf8)) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let player = Player.forTests(client)
        let inbox = InboxStore(fileURL: nil, shows: ShowSettingsStore(fileURL: nil))
        inbox.file([], progress: [:], queue: player.queue)
        inbox.file([episode(0, at: 10)], progress: [:], queue: player.queue)
        let waiting = try #require(inbox.entries.first)
        let episodeID = try #require(waiting.episode?.id)

        EntryActions(entry: waiting, player: player, inbox: inbox).all.first { $0.id == "Mark as Played" }!.run()
        #expect(inbox.entries.isEmpty)
        for _ in 0..<200 where !player.outbox.finished.contains(waiting.id) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(player.outbox.finished == [waiting.id], "shown as played once the server knows")
        let request = try #require(server.requests(to: "/api/me/progress/\(show.id)/\(episodeID)").first)
        #expect(request.httpMethod == "PATCH")
        #expect(request.jsonBody?["isFinished"] as? Bool == true)
    }

    /// A row that is still on screen, or a swipe under way, has an entry as it was before a sync
    /// corrected it.
    @Test func anEntryCorrectedMeanwhileIsTriagedAllTheSame() throws {
        let inbox = InboxStore(fileURL: nil, shows: ShowSettingsStore(fileURL: nil)), queue = QueueStore(fileURL: nil)
        inbox.file([], progress: [:], queue: queue)
        inbox.file([episode(0, at: 10), episode(1, at: 20)], progress: [:], queue: queue)
        let shown = inbox.entries
        inbox.update(Dictionary(uniqueKeysWithValues: shown.map { ($0.id, MediaDetails(item: show.changed(at: 1_900_000_000_000), episode: $0.episode)) }))
        #expect(inbox.entries.map(\.id) == shown.map(\.id))
        #expect(inbox.entries != shown)

        inbox.archive(shown[0])
        #expect(inbox.entries.count == 1)
        inbox.queue(shown[1], at: .last, in: queue, playing: nil)
        #expect(inbox.entries.isEmpty)
        #expect(inbox.lastTriage?.entries.count == 1)
    }

    @Test func triageAndUndo() throws {
        let shows = ShowSettingsStore(fileURL: nil)
        let inbox = InboxStore(fileURL: nil, shows: shows)
        let queue = QueueStore(fileURL: nil)
        inbox.file([], progress: [:], queue: queue)
        inbox.file([book(0, at: 10), book(1, at: 20), book(2, at: 30)], progress: [:], queue: queue)
        #expect(titles(inbox.entries) == ["Moby-Dick", "A Study in Scarlet", "Pride and Prejudice"])

        inbox.queue(inbox.entries[1], at: .last, in: queue, playing: nil)
        #expect(titles(inbox.entries) == ["Moby-Dick", "Pride and Prejudice"])
        #expect(titles(queue.entries) == ["A Study in Scarlet"])
        inbox.undo(in: queue)
        #expect(titles(inbox.entries) == ["Moby-Dick", "A Study in Scarlet", "Pride and Prejudice"])
        #expect(queue.entries.isEmpty)

        inbox.archive(inbox.entries[0])
        #expect(titles(inbox.entries) == ["A Study in Scarlet", "Pride and Prejudice"])
        inbox.archiveAll()
        #expect(inbox.entries.isEmpty)
        inbox.undo(in: queue)
        #expect(titles(inbox.entries) == ["A Study in Scarlet", "Pride and Prejudice"])
    }

    @Test func persistsEntriesSettingsAndWatermark() {
        let file = FileManager.default.temporaryDirectory.appending(path: "cabs-inbox-\(UUID().uuidString)/inbox.json")
        let showsFile = file.deletingLastPathComponent().appending(path: "shows.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let queue = QueueStore(fileURL: nil)

        let shows = ShowSettingsStore(fileURL: showsFile)
        let inbox = InboxStore(fileURL: file, shows: shows)
        inbox.file([book(0, at: 10)], progress: [:], queue: queue)
        inbox.file([book(1, at: 20)], progress: [:], queue: queue)
        shows.update(show.id) { $0.route = .queue; $0.speed = 1.5; $0.skipIntro = 30 }

        let relaunchedShows = ShowSettingsStore(fileURL: showsFile)
        let relaunched = InboxStore(fileURL: file, shows: relaunchedShows)
        #expect(titles(relaunched.entries) == ["A Study in Scarlet"])
        #expect(relaunchedShows.settings(for: show.id) == ShowSettings(route: .queue, speed: 1.5, skipIntro: 30))
        relaunchedShows.update(show.id) { $0 = ShowSettings() }
        #expect(ShowSettingsStore(fileURL: showsFile).settings(for: show.id) == ShowSettings(), "defaults aren't stored")
        relaunched.file([book(1, at: 20)], progress: [:], queue: queue)
        #expect(relaunched.entries.count == 1, "watermark survived: nothing new")
    }
}

extension LiveServerTests {
    /// Real recent-episodes and items data, filed as if everything had just arrived.
    @MainActor
    @Test func inboxFilesRealArrivals() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let progress = try await client.mediaProgress()
        let podcasts = try #require(try await client.libraries().first { $0.mediaType == .podcast })
        let podcastItems = try await client.items(in: podcasts.id, page: 0, limit: 50).results
        let signal = try #require(podcastItems.first { $0.title == "Signal and Noise" })

        let recent = try await client.recentEpisodes(in: podcasts.id, limit: 50)
        #expect(Set(recent.map(\.entry.item.title)) == ["Field Notes Radio", "Signal and Noise"])
        #expect(recent.allSatisfy { $0.entry.item.title == "Field Notes Radio" || $0.entry.item.title == "Signal and Noise" })
        #expect(recent.allSatisfy { $0.episode.addedAt != nil && $0.entry.item.hasCover })

        let shows = ShowSettingsStore(fileURL: nil)
        let inbox = InboxStore(fileURL: nil, shows: shows)
        let queue = QueueStore(fileURL: nil)
        inbox.file([(recent[0].entry, 0)], progress: [:], queue: queue) // pretend the last check was long ago
        shows.update(signal.id) { $0.route = .queue }
        // As if nothing had been listened to yet: every arrival is filed.
        try await inbox.refresh(client: client, queue: queue, progress: [:])

        #expect(queue.entries.count == 2 && queue.entries.allSatisfy { $0.item.id == signal.id }, "Signal and Noise episodes go to the Queue")
        #expect(!inbox.entries.isEmpty)
        #expect(inbox.entries.allSatisfy { $0.item.id != signal.id })

        // With what the account has really listened to: nothing started stays in the Inbox.
        inbox.file([], progress: progress, queue: queue)
        #expect(inbox.entries.allSatisfy { progress[$0.id] == nil })
    }
}

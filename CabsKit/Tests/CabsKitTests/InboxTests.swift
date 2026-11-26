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
        let inbox = InboxStore(fileURL: nil)
        let queue = QueueStore(fileURL: nil)
        inbox.file([book(0, at: 100), episode(0, at: 90)], progress: [:], queue: queue)
        #expect(inbox.entries.isEmpty)

        inbox.file([book(0, at: 100), book(1, at: 150)], progress: [:], queue: queue)
        #expect(titles(inbox.entries) == ["A Study in Scarlet"])
    }

    @Test func newArrivalsAreFiledByRoute() {
        let inbox = InboxStore(fileURL: nil)
        let queue = QueueStore(fileURL: nil)
        inbox.file([book(0, at: 100)], progress: [:], queue: queue)

        let started = try! JSONDecoder().decode(MediaProgress.self, from: Data(#"{"libraryItemId":"\#(books[2].id)","episodeId":null,"duration":120,"progress":0.1,"currentTime":12,"isFinished":false}"#.utf8))
        queue.add(books[3], at: .last)
        inbox.setRoute(.queue, for: show.id)
        inbox.file([
            book(1, at: 110),          // new book → Inbox
            book(2, at: 120),          // already started → skipped
            book(3, at: 130),          // already queued → skipped
            episode(0, at: 140),       // show routes to the Queue
            book(0, at: 100),          // old → ignored
        ], progress: [started.key: started], queue: queue)

        #expect(titles(inbox.entries) == ["A Study in Scarlet"])
        #expect(titles(queue.entries) == ["Frankenstein", "Ep. 87: Why Bridges Hum"])

        inbox.setRoute(.archive, for: show.id)
        inbox.file([episode(1, at: 200)], progress: [:], queue: queue)
        #expect(titles(inbox.entries) == ["A Study in Scarlet"])
        #expect(queue.entries.count == 2)

        inbox.setRoute(.inbox, for: show.id)
        inbox.file([episode(1, at: 200), book(2, at: 210)], progress: [:], queue: queue)
        #expect(titles(inbox.entries) == ["Moby-Dick", "A Study in Scarlet"], "200 was already seen; 210 is new")
    }

    @Test func newestIsOnTopAndStartedEntriesLeave() {
        let inbox = InboxStore(fileURL: nil)
        let queue = QueueStore(fileURL: nil)
        inbox.file([], progress: [:], queue: queue)
        inbox.file([book(1, at: 10), book(2, at: 30), episode(0, at: 20)], progress: [:], queue: queue)
        #expect(titles(inbox.entries) == ["Moby-Dick", "Ep. 87: Why Bridges Hum", "A Study in Scarlet"])

        let finished = try! JSONDecoder().decode(MediaProgress.self, from: Data(#"{"libraryItemId":"\#(books[2].id)","episodeId":null,"duration":120,"progress":1,"currentTime":120,"isFinished":true}"#.utf8))
        queue.add(books[1], at: .last)
        inbox.file([], progress: [finished.key: finished], queue: queue)
        #expect(titles(inbox.entries) == ["Ep. 87: Why Bridges Hum"])
    }

    @Test func triageAndUndo() throws {
        let inbox = InboxStore(fileURL: nil)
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

    @Test func persistsEntriesRoutesAndWatermark() {
        let file = FileManager.default.temporaryDirectory.appending(path: "cabs-inbox-\(UUID().uuidString)/inbox.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let queue = QueueStore(fileURL: nil)

        let inbox = InboxStore(fileURL: file)
        inbox.file([book(0, at: 10)], progress: [:], queue: queue)
        inbox.file([book(1, at: 20)], progress: [:], queue: queue)
        inbox.setRoute(.queue, for: show.id)

        let relaunched = InboxStore(fileURL: file)
        #expect(titles(relaunched.entries) == ["A Study in Scarlet"])
        #expect(relaunched.route(for: show.id) == .queue)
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
        let shows = try await client.items(in: podcasts.id, page: 0, limit: 50).results
        let signal = try #require(shows.first { $0.title == "Signal and Noise" })

        let recent = try await client.recentEpisodes(in: podcasts.id, limit: 50)
        #expect(Set(recent.map(\.entry.item.title)) == ["Field Notes Radio", "Signal and Noise"])
        #expect(recent.allSatisfy { $0.entry.item.title == "Field Notes Radio" || $0.entry.item.title == "Signal and Noise" })
        #expect(recent.allSatisfy { $0.episode.addedAt != nil && $0.entry.item.hasCover })

        let inbox = InboxStore(fileURL: nil)
        let queue = QueueStore(fileURL: nil)
        inbox.file([(recent[0].entry, 0)], progress: [:], queue: queue) // pretend the last check was long ago
        inbox.setRoute(.queue, for: signal.id)
        try await inbox.refresh(client: client, queue: queue)

        #expect(queue.entries.count == 2 && queue.entries.allSatisfy { $0.item.id == signal.id }, "Signal and Noise episodes go to the Queue")
        #expect(!inbox.entries.isEmpty)
        #expect(inbox.entries.allSatisfy { progress[$0.id] == nil }, "nothing started is in the Inbox")
        #expect(inbox.entries.allSatisfy { $0.item.id != signal.id })
    }
}

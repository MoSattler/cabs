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
        queue.remove(atOffsets: [0])
        queue.remove(queue.entries[0].id)
        #expect(titles(queue) == ["A Study in Scarlet", "Moby-Dick"])

        let finished = try! Fixture.decode(MediaProgress.self, "finished-progress", replacing: books[1].id)
        queue.removeFinished([finished.key: finished])
        #expect(titles(queue) == ["Moby-Dick"])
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
        let json = #"{"libraryItemId":"\#(itemID)","episodeId":null,"duration":50,"progress":1,"currentTime":50,"isFinished":true}"#
        return try JSONDecoder().decode(MediaProgress.self, from: Data(json.utf8))
    }
}

extension LiveServerTests {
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
        // Twice: if an earlier run finished it, un-finishing first resets the position to 0.
        for _ in 0..<2 {
            try await client.updateProgress(itemID: frankenstein.id, episodeID: nil, currentTime: 48, duration: 60)
        }

        let queue = QueueStore(fileURL: nil)
        queue.add(study, at: .last)
        let player = Player(client: client, queue: queue, deviceID: "cabs-tests")
        player.avPlayer.isMuted = true
        await player.play(frankenstein)
        player.setRate(2)
        #expect(queue.entries.map(\.title) == ["Frankenstein", "A Study in Scarlet"])

        for _ in 0..<60 where player.session?.libraryItemId != study.id {
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(player.session?.libraryItemId == study.id, "did not move on to the next item")
        #expect(queue.entries.map(\.title) == ["A Study in Scarlet"])
        try await Task.sleep(for: .seconds(1))
        #expect(player.isPlaying)
        await player.stop()

        let saved = try await client.mediaProgress()[ProgressKey(itemID: frankenstein.id)]
        #expect(saved?.isFinished == true)
    }
}

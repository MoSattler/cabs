import Foundation
import os
import Testing
@testable import CabsKit

extension LibraryItem {
    /// The item after someone changed something about it on the server.
    func changed(at date: Double) -> LibraryItem {
        LibraryItem(id: id, libraryId: libraryId, mediaType: mediaType, addedAt: addedAt, updatedAt: date, media: media, recentEpisode: recentEpisode)
    }
}

/// What is corrected on the server (titles, covers, chapters) reaches everything this device
/// keeps of it. The server has a book in three files and a podcast with two episodes.
@MainActor
@Suite(.takingTurns) struct CorrectionTests {
    let book = try! Fixture.decode(LibraryItem.self, "book-expanded") // Pride and Prejudice, 3 chapters
    let show = try! Fixture.decode(LibraryItem.self, "podcast-expanded") // Signal and Noise, 2 episodes
    /// The server's answers, by path.
    private let answers = OSAllocatedUnfairLock(initialState: [String: Data]())
    /// Where the files would be, so that nothing is asked for on the network.
    private let address = URL(filePath: "/nowhere", directoryHint: .isDirectory)

    private var key: ProgressKey { ProgressKey(itemID: book.id) }
    private var episodes: [Episode] { show.media.episodes! }
    private var bookPath: String { "api/items/\(book.id)" }
    private var showsPath: String { "api/libraries/\(show.libraryId)/items" }
    private func path(_ episode: Episode) -> String { "api/podcasts/\(show.id)/episode/\(episode.id)" }

    init() throws {
        let answers = answers
        func answer(_ path: String, _ object: Any) { answers.withLock { [data = StubServer.json(object)] in $0[path] = data } }
        let podcast = try JSONSerialization.jsonObject(with: Fixture.data("podcast-expanded")) as! [String: Any]
        for episode in (podcast["media"] as! [String: Any])["episodes"] as! [[String: Any]] {
            // An episode asked for by itself comes without these.
            answer("api/podcasts/\(show.id)/episode/\(episode["id"]!)", episode.filter { !["audioTrack", "duration", "size"].contains($0.key) })
        }
        var listed = podcast, media = podcast["media"] as! [String: Any]
        media["episodes"] = nil
        listed["media"] = media
        answer(showsPath, ["results": [listed], "total": 1])
        answer(bookPath, try JSONSerialization.jsonObject(with: Fixture.data("book-expanded")))
        let session = try JSONSerialization.jsonObject(with: Fixture.data("play-session")) as! [String: Any]
        answer("\(bookPath)/play", session)
        answer("api/session/\(session["id"]!)", session)
        answer("api/me", ["mediaProgress": []])
        answer("api/authorize", ["user": ["permissions": ["download": true]]])
        answer("api/libraries", ["libraries": [["id": book.libraryId, "name": "Audiobooks", "mediaType": "book"], ["id": show.libraryId, "name": "Podcasts", "mediaType": "podcast"]]])
        try answerQueue()
    }

    /// The Queue as the server has it: the book, then the first episode.
    private func answerQueue() throws {
        func object(_ path: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: answer(path)) as! [String: Any] }
        let listed = try (object(showsPath)["results"] as! [[String: Any]])[0]
        let parts = try [(book.libraryId, ["libraryItem": object(bookPath)]), (show.libraryId, ["libraryItem": listed, "episode": object(path(episodes[0]))])]
        for (index, (library, item)) in parts.enumerated() {
            let playlist: [String: Any] = [
                "id": "playlist-\(index)", "libraryId": library, "name": "Cabs Queue", "description": "Places in the Cabs Queue: \(index + 1)", "createdAt": 1, "items": [item],
            ]
            let one = StubServer.json(playlist), all = StubServer.json(["results": [playlist]])
            answers.withLock { $0["api/playlists/playlist-\(index)"] = one; $0["api/libraries/\(library)/playlists"] = all }
        }
    }

    private func answer(_ path: String) throws -> Data {
        let data = answers.withLock { $0[path] }
        return try #require(data)
    }

    private func correct(_ path: String, _ change: (inout [String: Any]) -> Void) throws {
        var object = try JSONSerialization.jsonObject(with: answer(path)) as! [String: Any]
        change(&object)
        answers.withLock { [data = StubServer.json(object)] in $0[path] = data }
        try answerQueue()
    }

    /// Gives a book or a podcast another title. Any change to one, also to its cover alone, moves
    /// its `updatedAt`.
    private static func rename(_ item: inout [String: Any], _ title: String) {
        var media = item["media"] as! [String: Any], metadata = media["metadata"] as! [String: Any]
        metadata["title"] = title
        media["metadata"] = metadata
        item["media"] = media
        item["updatedAt"] = 1_900_000_000_000
    }

    private func correctBook(replacingFiles: Bool = false) throws {
        try correct(bookPath) {
            Self.rename(&$0, "Pride and Prejudice (Annotated)")
            var media = $0["media"] as! [String: Any]
            media["chapters"] = [["id": 0, "start": 0, "end": 30, "title": "Volume 1"], ["id": 1, "start": 30, "end": 135, "title": "Volume 2"]]
            if replacingFiles {
                var tracks = media["tracks"] as! [[String: Any]]
                tracks[2]["duration"] = 50
                media["tracks"] = tracks
            }
            $0["media"] = media
        }
    }

    private func correctPodcast() throws {
        try correct(path(episodes[0])) { $0["title"] = "Ep. 87: Why Bridges Sing" }
        try correct(path(episodes[1])) { $0["title"] = "Ep. 88: The Sound of an Empty Mall" }
        try correct(showsPath) {
            var shows = $0["results"] as! [[String: Any]]
            Self.rename(&shows[0], "Signal & Noise")
            $0["results"] = shows
        }
    }

    /// The book and one episode in the Queue, the other episode in the Inbox, and the book in the
    /// player.
    private func session() async throws -> Session {
        let server = StubServer { [answers, address] request in
            answers.withLock { $0[String(request.url!.path().dropFirst(address.path().count))] }.map { (200, $0) } ?? (404, Data())
        }
        var credentials = server.credentials()
        credentials.serverURL = address
        let session = Session(client: APIClient(credentials: credentials, store: InMemoryCredentialStore(), transport: server.transport), storage: .temporary)
        session.queue.add(book, at: .last)
        session.queue.add(show, episode: episodes[0], at: .last)
        session.inbox.file([], progress: [:], queue: session.queue)
        session.inbox.file([(MediaEntry(item: show, episode: episodes[1]), 1)], progress: [:], queue: session.queue)
        await session.player.play(book, paused: true)
        for _ in 0..<100 where session.downloads.downloads[key] == nil { try await Task.sleep(for: .milliseconds(10)) }
        return session
    }

    @Test func aSyncTakesOverWhatWasCorrected() async throws {
        let session = try await session()
        #expect(session.queue.entries.map(\.title) == ["Pride and Prejudice", "Ep. 87: Why Bridges Hum"])
        #expect(session.downloads.downloads[key]?.chapters == book.media.chapters)

        try correctBook()
        try correctPodcast()
        await session.refresh()

        #expect(session.queue.entries.map(\.title) == ["Pride and Prejudice (Annotated)", "Ep. 87: Why Bridges Sing"])
        #expect(session.queue.entries.map(\.subtitle) == ["Jane Austen", "Signal & Noise"])
        #expect(session.queue.entries.map(\.duration) == [135, 40], "an episode's length is elsewhere in this answer")
        #expect(session.inbox.entries.map(\.title) == ["Ep. 88: The Sound of an Empty Mall"])
        #expect(session.inbox.entries.map(\.subtitle) == ["Signal & Noise"])
        let covers = (session.queue.entries + session.inbox.entries).map(\.item.updatedAt)
        #expect(covers == [1_900_000_000_000, 1_900_000_000_000, 1_900_000_000_000], "their covers are fetched again")
        #expect(session.downloads.downloads[key]?.entry.title == "Pride and Prejudice (Annotated)")
        #expect(session.downloads.downloads[key]?.chapters.map(\.title) == ["Volume 1", "Volume 2"])
        #expect(session.player.loaded?.title == "Pride and Prejudice (Annotated)")
        #expect(session.player.loaded?.item.updatedAt == 1_900_000_000_000)
        #expect(session.player.timeline?.chapters.map(\.title) == ["Volume 1", "Volume 2"])
        await session.end()
    }

    /// Chapters are times in the files. For files that were replaced on the server they don't fit
    /// the ones on this device, which are the old ones.
    @Test func chaptersOfOtherFilesAreNotTakenOver() async throws {
        let session = try await session()
        try correctBook(replacingFiles: true)
        await session.syncQueue()

        #expect(session.queue.entries.first?.title == "Pride and Prejudice (Annotated)")
        #expect(session.downloads.downloads[key]?.entry.title == "Pride and Prejudice (Annotated)")
        #expect(session.downloads.downloads[key]?.chapters == book.media.chapters)
        #expect(session.player.loaded?.title == "Pride and Prejudice (Annotated)")
        #expect(session.player.timeline?.chapters.map(\.title) == ["Chapter 1", "Chapter 2", "Chapter 3"])
        await session.end()
    }

    /// Sleep at the end of the chapter, while the chapters change under it: the one being heard,
    /// so far the last one, now ends at 0:21.
    @Test func theSleepTimerGoesByTheNewChapters() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "cabs-corrections-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try DownloadManager.storeSilence(for: [book], in: root)
        let server = StubServer { _ in throw URLError(.notConnectedToInternet) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let downloads = DownloadManager.forTests(client, root: root), player = Player.forTests(client, downloads: downloads)
        await player.play(book, from: 20)
        player.setSleepTimer(.endOfChapter)

        try correct(bookPath) {
            var media = $0["media"] as! [String: Any], tracks = media["tracks"] as! [[String: Any]]
            tracks = [tracks[0].merging(["duration": 60]) { $1 }]
            media["tracks"] = tracks
            media["chapters"] = [["id": 0, "start": 0, "end": 21, "title": "Volume 1"], ["id": 1, "start": 21, "end": 60, "title": "Volume 2"]]
            $0["media"] = media
        }
        let corrected = try JSONDecoder().decode(LibraryItem.self, from: answer(bookPath))
        player.update([key: MediaDetails(item: corrected, episode: nil)])
        #expect(player.isPlaying, "goes on without a break")
        #expect((20...21).contains(player.currentTime))
        #expect(player.currentChapter?.title == "Volume 1")

        for _ in 0..<200 where player.isPlaying { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!player.isPlaying)
        #expect((20.5...21.5).contains(player.currentTime), "stopped at the chapter's end: \(player.currentTime)")
        await player.stop()
    }

    /// Without the list of podcasts an episode still gets its new title. What the server has no
    /// readable answer for stays as it is, in its place.
    @Test func whatTheServerCannotAnswerForStays() async throws {
        let session = try await session()
        try correctPodcast()
        let library = book.libraryId, showsPath = showsPath
        answers.withLock { $0["api/libraries/\(library)/playlists"] = Data("<html>".utf8); $0[showsPath] = nil }
        await session.refresh()

        #expect(session.queue.entries.map(\.title) == ["Pride and Prejudice", "Ep. 87: Why Bridges Hum"])
        #expect(session.player.loaded?.title == "Pride and Prejudice")
        #expect(session.downloads.downloads[key]?.chapters == book.media.chapters)
        #expect(session.inbox.entries.map(\.title) == ["Ep. 88: The Sound of an Empty Mall"])
        #expect(session.inbox.entries.map(\.subtitle) == ["Signal and Noise"])
        await session.end()
    }

    @Test func whatWasTakenOverIsThereAfterARelaunch() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "cabs-corrections-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let queueFile = root.appending(path: "queue.json"), inboxFile = root.appending(path: "inbox.json")
        let shows = ShowSettingsStore(fileURL: nil), server = StubServer { _ in (404, Data()) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        try DownloadManager.storeSilence(for: [book], in: root)
        let queue = QueueStore(fileURL: queueFile), inbox = InboxStore(fileURL: inboxFile, shows: shows), downloads = DownloadManager.forTests(client, root: root)
        queue.add(book, at: .last)
        inbox.file([], progress: [:], queue: QueueStore(fileURL: nil))
        inbox.file([(MediaEntry(item: book, episode: nil), 1)], progress: [:], queue: QueueStore(fileURL: nil))

        try correctBook()
        let corrected = try JSONDecoder().decode(LibraryItem.self, from: answer(bookPath))
        let details = [key: MediaDetails(item: corrected, episode: nil)]
        queue.update(details)
        inbox.update(details)
        downloads.update(details)

        #expect(QueueStore(fileURL: queueFile).entries == [MediaEntry(item: corrected, episode: nil)])
        #expect(InboxStore(fileURL: inboxFile, shows: shows).entries == [MediaEntry(item: corrected, episode: nil)])
        #expect(DownloadManager.forTests(client, root: root).downloads[key]?.entry == MediaEntry(item: corrected, episode: nil))
    }
}

import Foundation
import Testing
@testable import CabsKit

extension Player {
    /// A player with an in-memory queue and outbox and downloads in a fresh temporary folder.
    static func forTests(
        _ client: APIClient, queue: QueueStore = QueueStore(fileURL: nil), downloads: DownloadManager? = nil,
        outbox: ProgressOutbox = ProgressOutbox(fileURL: nil), shows: ShowSettingsStore = ShowSettingsStore(fileURL: nil)
    ) -> Player {
        let player = Player(
            client: client, queue: queue,
            downloads: downloads ?? DownloadManager.forTests(client),
            outbox: outbox, shows: shows, deviceID: "cabs-tests"
        )
        player.avPlayer.isMuted = true
        return player
    }
}

extension DownloadManager {
    static func forTests(_ client: APIClient, root: URL = FileManager.default.temporaryDirectory.appending(path: "cabs-downloads-\(UUID().uuidString)")) -> DownloadManager {
        DownloadManager(client: client, root: root, configuration: .default)
    }
}

@MainActor
@Suite struct DownloadStateTests {
    /// Off Wi-Fi an unfinished download says it is waiting, as in Castro; a finished one is
    /// still downloaded.
    @Test func unfinishedDownloadsWaitForWiFi() throws {
        let books = try Fixture.decode(ItemsPage.self, "items-page").results
        let waiting = MediaEntry(item: books[0], episode: nil), done = MediaEntry(item: books[1], episode: nil)
        func download(_ entry: MediaEntry, isDone: Bool) -> DownloadManager.Download {
            let track = DownloadManager.Download.Track(index: 1, startOffset: 0, duration: 60, path: "api/items/\(entry.item.id)/file/1/download", fileName: "1.mp3", size: 100, isDone: isDone)
            return DownloadManager.Download(entry: entry, chapters: [], duration: 60, folder: entry.item.id, tracks: [track])
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "cabs-downloads-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode([download(waiting, isDone: false), download(done, isDone: true)]).write(to: root.appending(path: "downloads.json"))
        let server = StubServer { _ in (200, Data()) }
        // Checked without suspending, before the manager's look for orphaned downloads runs.
        let downloads = DownloadManager.forTests(APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport), root: root)

        downloads.isWaitingForWiFi = false
        #expect(downloads.state(of: waiting.id) == .downloading(fraction: 0))
        downloads.isWaitingForWiFi = true
        #expect(downloads.state(of: waiting.id) == .waitingForWiFi)
        #expect(downloads.state(of: done.id) == .done)
    }
}

@MainActor
@Suite struct ProgressOutboxTests {
    let key = ProgressKey(itemID: "item1")

    @Test func listeningAddsUpAndGoesAsOneSession() async throws {
        let server = StubServer { _ in (200, Data("OK".utf8)) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let outbox = ProgressOutbox(fileURL: nil)
        outbox.record(key, title: "Moby-Dick", startTime: 100, currentTime: 115, duration: 500, listened: 15, at: Date(timeIntervalSince1970: 2000))
        outbox.record(key, title: "Moby-Dick", startTime: 100, currentTime: 130, duration: 500, listened: 15, at: Date(timeIntervalSince1970: 2015))
        #expect(outbox.pending[key]?.timeListening == 30)
        #expect(outbox.startPosition(for: key) == 130)

        await outbox.flush(client: client, deviceID: "device-1")

        #expect(outbox.pending.isEmpty)
        #expect(outbox.startPosition(for: key) == 130, "the position is still known for the next offline start")
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/api/session/local")
        let body = try #require(request.jsonBody)
        #expect(UUID(uuidString: body["id"] as? String ?? "") != nil, "the server requires a UUID")
        #expect(body["libraryItemId"] as? String == "item1")
        #expect(body["mediaType"] as? String == "book")
        #expect(body["startTime"] as? Double == 100)
        #expect(body["currentTime"] as? Double == 130)
        #expect(body["timeListening"] as? Double == 30)
        #expect(body["startedAt"] as? Double == 1_985_000, "began 15 s before the first record")
        #expect(body["updatedAt"] as? Double == 2_015_000)
        #expect((body["deviceInfo"] as? [String: Any])?["deviceId"] as? String == "device-1")
    }

    @Test func keepsWhatCouldNotBeSentAndDropsWhatTheServerNoLongerHas() async {
        let gone = ProgressKey(itemID: "gone")
        let server = StubServer { request in
            if request.jsonBody?["libraryItemId"] as? String == "gone" { return (500, Data("Media item not found".utf8)) }
            throw URLError(.notConnectedToInternet)
        }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let outbox = ProgressOutbox(fileURL: nil)
        outbox.record(key, title: "Moby-Dick", startTime: 0, currentTime: 30, duration: 500, listened: 30)
        outbox.record(gone, title: "Deleted", startTime: 0, currentTime: 30, duration: 500, listened: 30)

        await outbox.flush(client: client, deviceID: "device-1")

        #expect(Array(outbox.pending.keys) == [key])
    }

    @Test func remembersServerPositionsForOfflineStarts() {
        let outbox = ProgressOutbox(fileURL: nil)
        let finished = ProgressKey(itemID: "done")
        outbox.remember([
            key: MediaProgress(id: "p1", libraryItemId: "item1", episodeId: nil, duration: 500, progress: 0.4, currentTime: 200, isFinished: false, lastUpdate: 1, hideFromContinueListening: false),
            finished: MediaProgress(id: "p2", libraryItemId: "done", episodeId: nil, duration: 500, progress: 1, currentTime: 500, isFinished: true, lastUpdate: 1, hideFromContinueListening: false),
        ], for: [key, finished, ProgressKey(itemID: "never-started")])
        #expect(outbox.startPosition(for: key) == 200)
        #expect(outbox.startPosition(for: finished) == 0, "finished items start over")
        #expect(outbox.startPosition(for: ProgressKey(itemID: "never-started")) == nil)
        #expect(outbox.pending.isEmpty, "remembering is not something to send")

        outbox.note(key, currentTime: 230)
        #expect(outbox.startPosition(for: key) == 230, "where the player got to wins")
        #expect(outbox.pending.isEmpty)
    }

    @Test func survivesRelaunch() {
        let file = FileManager.default.temporaryDirectory.appending(path: "cabs-outbox-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        ProgressOutbox(fileURL: file).record(key, title: "Moby-Dick", startTime: 0, currentTime: 33, duration: 100, listened: 33)
        let relaunched = ProgressOutbox(fileURL: file)
        #expect(relaunched.pending[key]?.timeListening == 33)
        #expect(relaunched.startPosition(for: key) == 33)
    }
}

extension LiveServerTests {
    /// Downloads a three-file book, then plays it with the server unreachable: the files play
    /// across the boundary, the position waits in the outbox, and reaches the server later.
    @MainActor
    @Test func downloadsAndPlaysOffline() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let books = try #require(try await client.libraries().first { $0.mediaType == .book })
        let pride = try #require(try await client.items(in: books.id, page: 0, limit: 50).results.first { $0.title == "Pride and Prejudice" })
        let key = ProgressKey(itemID: pride.id)

        let root = FileManager.default.temporaryDirectory.appending(path: "cabs-downloads-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let downloads = DownloadManager.forTests(client, root: root)
        try await downloads.download(pride)
        for _ in 0..<80 where downloads.state(of: key) != .done {
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(downloads.state(of: key) == .done)
        let local = try #require(downloads.localPlayback(for: key))
        #expect(local.urls.count == 3)
        #expect(local.urls.allSatisfy { ((try? FileManager.default.attributesOfItem(atPath: $0.path())[.size] as? Int) ?? 0) > 100_000 })
        #expect(local.download.chapters.count == 3)

        // A relaunch finds the download again.
        #expect(DownloadManager.forTests(client, root: root).state(of: key) == .done)

        // Offline: same account, server unreachable.
        var offlineCredentials = credentials
        offlineCredentials.serverURL = URL(string: "http://127.0.0.1:9")!
        let offline = APIClient(credentials: offlineCredentials, store: InMemoryCredentialStore(offlineCredentials))
        // The device last saw the server at 0:43; offline listening picks up there.
        try await client.setProgress(itemID: pride.id, currentTime: 43, duration: 135)
        let statsBefore = try await client.send("api/me/listening-stats").decode(ListeningStats.self).totalTime
        let outbox = ProgressOutbox(fileURL: nil)
        outbox.remember(try await client.mediaProgress(), for: [key])
        let player = Player.forTests(offline, downloads: DownloadManager.forTests(offline, root: root), outbox: outbox)

        await player.play(pride)
        #expect(player.errorMessage == nil)
        #expect(player.loaded?.isLocal == true)
        for _ in 0..<40 where player.currentTime <= 45.5 { // up to 10 s, however busy the machine is
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(player.currentTime > 45.5, "did not cross into the second downloaded file")
        player.pause()
        let pending = try #require(outbox.pending[key])
        #expect(abs(pending.currentTime - player.currentTime) < 0.5)
        #expect(pending.timeListening > 2, "listened seconds are kept for the server's stats")
        await player.stop()
        #expect(outbox.pending[key] == pending, "closing without more listening adds nothing")

        // Back online: the position and the time listened reach the server.
        await outbox.flush(client: client, deviceID: "cabs-tests")
        #expect(outbox.pending[key] == nil)
        let saved = try #require(try await client.mediaProgress()[key])
        #expect(abs(saved.currentTime - pending.currentTime) < 1)
        let statsAfter = try await client.send("api/me/listening-stats").decode(ListeningStats.self).totalTime
        #expect(statsAfter - statsBefore > 2, "offline listening counts in the server's stats (\(statsBefore) → \(statsAfter))")

        downloads.delete(key)
        #expect(downloads.state(of: key) == .none)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: local.download.folder).path()))
    }

    /// Opus in Ogg is a format Cabs only streams, converted by the server; it isn't downloaded.
    @MainActor
    @Test func refusesToDownloadWhatOnlyStreams() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let books = try #require(try await client.libraries().first { $0.mediaType == .book })
        let opus = try #require(try await client.items(in: books.id, page: 0, limit: 50).results.first { $0.title == "The Time Machine" })
        let downloads = DownloadManager.forTests(client)
        await #expect(throws: CabsError.formatNotDownloadable) { try await downloads.download(opus) }
        #expect(downloads.state(of: ProgressKey(itemID: opus.id)) == .none)
    }

    @MainActor
    @Test func downloadsAnEpisode() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let podcasts = try #require(try await client.libraries().first { $0.mediaType == .podcast })
        let show = try #require(try await client.items(in: podcasts.id, page: 0, limit: 50).results.first { $0.title == "Signal and Noise" })
        let episode = try #require(try await client.item(show.id).media.episodes?.first)
        let key = ProgressKey(itemID: show.id, episodeID: episode.id)

        let root = FileManager.default.temporaryDirectory.appending(path: "cabs-downloads-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let downloads = DownloadManager.forTests(client, root: root)
        try await downloads.download(show, episode: episode)
        for _ in 0..<40 where downloads.state(of: key) != .done {
            try await Task.sleep(for: .milliseconds(250))
        }
        let local = try #require(downloads.localPlayback(for: key))
        #expect(local.urls.count == 1)
        #expect(local.urls[0].pathExtension == "mp3")
        #expect(local.download.entry.title == episode.title)
    }
}

struct ListeningStats: Decodable {
    let totalTime: Double
}

extension APIClient {
    /// `PATCH /api/me/progress/<item>[/<episode>]`: puts the test account at `currentTime`.
    /// (The app itself reports progress through listening sessions.) With `isFinished` left
    /// out, the server keeps the position and decides finished or not by its own rules.
    func setProgress(itemID: String, episodeID: String? = nil, currentTime: Double, duration: Double) async throws {
        struct Body: Encodable { let currentTime: Double; let duration: Double; let progress: Double }
        let path = ["api/me/progress", itemID, episodeID].compactMap(\.self).joined(separator: "/")
        _ = try await send(path, method: "PATCH", json: Body(currentTime: currentTime, duration: duration, progress: currentTime / duration))
    }
}

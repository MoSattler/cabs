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

@Suite struct TokenExpiryTests {
    @Test func readsExpiryFromJWT() {
        // {"alg":"HS256"} . {"userId":"u1","exp":1795736343} . signature
        let token = "eyJhbGciOiJIUzI1NiJ9.eyJ1c2VySWQiOiJ1MSIsImV4cCI6MTc5NTczNjM0M30.c2ln"
        #expect(APIClient.expiry(of: token) == Date(timeIntervalSince1970: 1_795_736_343))
        #expect(APIClient.expiry(of: "not-a-jwt") == nil)
        #expect(APIClient.expiry(of: "a.e30.c") == nil, "no exp claim")
    }
}

@MainActor
@Suite struct ProgressOutboxTests {
    let key = ProgressKey(itemID: "item1")

    @Test func keepsTheNewestUntilDelivered() {
        let outbox = ProgressOutbox(fileURL: nil)
        let first = outbox.record(key, currentTime: 10, duration: 100, at: Date(timeIntervalSince1970: 1000))
        let second = outbox.record(key, currentTime: 20, duration: 100, at: Date(timeIntervalSince1970: 1001))
        #expect(outbox.position(for: key)?.currentTime == 20)

        outbox.delivered(key, recordedAt: first) // an older sync finished late
        #expect(outbox.position(for: key)?.currentTime == 20)
        outbox.delivered(key, recordedAt: second)
        #expect(outbox.position(for: key) == nil)
    }

    @Test func flushSendsWhatsNewerThanTheServer() async throws {
        let older = ProgressKey(itemID: "older")
        let server = StubServer { request in
            if request.url?.path() == "/api/me" {
                // "older" was updated on the server at 5_000_000 ms; "item1" never.
                return (200, StubServer.json(["mediaProgress": [["libraryItemId": "older", "episodeId": NSNull(), "duration": 100, "progress": 0.5, "currentTime": 50, "isFinished": false, "lastUpdate": 5_000_000]]]))
            }
            return (200, Data("OK".utf8))
        }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let outbox = ProgressOutbox(fileURL: nil)
        outbox.record(key, currentTime: 42, duration: 100, at: Date(timeIntervalSince1970: 4000))
        outbox.record(older, currentTime: 10, duration: 100, at: Date(timeIntervalSince1970: 4000)) // 4_000_000 ms < server's

        await outbox.flush(client: client, deviceID: "cabs-tests")

        #expect(outbox.pending.isEmpty)
        let patches = server.requests.filter { $0.httpMethod == "PATCH" }
        #expect(patches.map { $0.url!.path() } == ["/api/me/progress/item1"])
        #expect(patches.first?.jsonBody?["currentTime"] as? Double == 42)
    }

    @Test func offlineListeningAddsUpAndGoesAsOneSession() async throws {
        let server = StubServer { _ in (200, Data("OK".utf8)) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let outbox = ProgressOutbox(fileURL: nil)
        outbox.recordOffline(key, title: "Moby-Dick", startTime: 100, currentTime: 115, duration: 500, listened: 15, at: Date(timeIntervalSince1970: 2000))
        outbox.recordOffline(key, title: "Moby-Dick", startTime: 100, currentTime: 130, duration: 500, listened: 15, at: Date(timeIntervalSince1970: 2015))
        outbox.delivered(key, recordedAt: 9_999_999) // an online sync must not drop unsent listening
        #expect(outbox.position(for: key)?.offline?.timeListening == 30)

        await outbox.flush(client: client, deviceID: "device-1")

        #expect(outbox.pending.isEmpty)
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.url?.path() == "/api/session/local")
        let body = try #require(request.jsonBody)
        #expect(body["libraryItemId"] as? String == "item1")
        #expect(body["mediaType"] as? String == "book")
        #expect(body["startTime"] as? Double == 100)
        #expect(body["currentTime"] as? Double == 130)
        #expect(body["timeListening"] as? Double == 30)
        #expect(body["startedAt"] as? Double == 1_985_000, "began 15 s before the first record")
        #expect(body["updatedAt"] as? Double == 2_015_000)
        #expect((body["deviceInfo"] as? [String: Any])?["deviceId"] as? String == "device-1")
    }

    @Test func movingWithoutListeningIsOnlyAPosition() {
        let outbox = ProgressOutbox(fileURL: nil)
        outbox.recordOffline(key, title: "Moby-Dick", startTime: 0, currentTime: 60, duration: 500, listened: 0)
        #expect(outbox.position(for: key)?.currentTime == 60)
        #expect(outbox.position(for: key)?.offline == nil)
    }

    @Test func remembersServerPositionsForOfflineStarts() {
        let outbox = ProgressOutbox(fileURL: nil)
        let finished = ProgressKey(itemID: "done")
        outbox.remember([
            key: MediaProgress(libraryItemId: "item1", episodeId: nil, duration: 500, progress: 0.4, currentTime: 200, isFinished: false, lastUpdate: 1),
            finished: MediaProgress(libraryItemId: "done", episodeId: nil, duration: 500, progress: 1, currentTime: 500, isFinished: true, lastUpdate: 1),
        ], for: [key, finished, ProgressKey(itemID: "never-started")])
        #expect(outbox.startPosition(for: key) == 200)
        #expect(outbox.startPosition(for: finished) == 0, "finished items start over")
        #expect(outbox.startPosition(for: ProgressKey(itemID: "never-started")) == nil)
        #expect(outbox.pending.isEmpty, "remembering is not something to send")

        outbox.record(key, currentTime: 230, duration: 500)
        #expect(outbox.startPosition(for: key) == 230, "what's waiting to be sent wins")
    }

    @Test func survivesRelaunch() {
        let file = FileManager.default.temporaryDirectory.appending(path: "cabs-outbox-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        ProgressOutbox(fileURL: file).record(key, currentTime: 33, duration: 100)
        #expect(ProgressOutbox(fileURL: file).position(for: key)?.currentTime == 33)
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
        for _ in 0..<2 { try await client.updateProgress(itemID: pride.id, episodeID: nil, currentTime: 43, duration: 135) }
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
        let pending = try #require(outbox.position(for: key))
        #expect(abs(pending.currentTime - player.currentTime) < 0.5)
        #expect((pending.offline?.timeListening ?? 0) > 2, "listened seconds are kept for the server's stats")
        await player.stop()
        #expect(outbox.position(for: key) == pending, "closing without more listening adds nothing")

        // Back online: the position and the time listened reach the server.
        await outbox.flush(client: client, deviceID: "cabs-tests")
        #expect(outbox.position(for: key) == nil)
        let saved = try #require(try await client.mediaProgress()[key])
        #expect(abs(saved.currentTime - pending.currentTime) < 1)
        let statsAfter = try await client.send("api/me/listening-stats").decode(ListeningStats.self).totalTime
        #expect(statsAfter - statsBefore > 2, "offline listening counts in the server's stats (\(statsBefore) → \(statsAfter))")

        downloads.delete(key)
        #expect(downloads.state(of: key) == .none)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: local.download.folder).path()))
    }

    /// Opus in Ogg can't be played from a file on iOS, so it can't be downloaded either.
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

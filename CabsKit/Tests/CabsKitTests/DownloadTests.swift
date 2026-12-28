import Foundation
import os
import Testing
@testable import CabsKit

extension Player {
    /// A player with an in-memory queue and outbox and downloads in a fresh temporary folder. On a
    /// Mac it doesn't announce what it plays, and plays it, muted, to the built-in speaker. Otherwise
    /// the Mac would take the headphones from an iPhone that plays to them, and stop it.
    static func forTests(
        _ client: APIClient, queue: QueueStore = QueueStore(fileURL: nil), downloads: DownloadManager? = nil,
        outbox: ProgressOutbox = ProgressOutbox(fileURL: nil), shows: ShowSettingsStore = ShowSettingsStore(fileURL: nil)
    ) -> Player {
        let player = Player(
            client: client, queue: queue,
            downloads: downloads ?? DownloadManager.forTests(client),
            outbox: outbox, shows: shows, deviceID: "cabs-tests", nowPlaying: nil
        )
        player.avPlayer.isMuted = true
        #if os(macOS)
        player.avPlayer.audioOutputDeviceUniqueID = "BuiltInSpeakerDevice"
        #endif
        return player
    }

    /// Waits until a moment more of what plays was heard.
    func listen(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let start = currentTime
        for _ in 0..<200 where currentTime < start + 0.1 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(currentTime >= start + 0.1, sourceLocation: sourceLocation)
    }
}

/// Runs eight tests at a time, for suites whose tests each play something. While dozens of players
/// start together, AVPlayer holds up the main thread for up to half a second again and again, and
/// what a test waits for comes too late.
struct TakingTurns: TestTrait, SuiteTrait, TestScoping {
    @MainActor private static var free = 8
    @MainActor private static var waiting: [CheckedContinuation<Void, Never>] = []

    var isRecursive: Bool { true }

    @MainActor func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable @concurrent () async throws -> Void) async throws {
        if Self.free > 0 { Self.free -= 1 } else { await withCheckedContinuation { Self.waiting.append($0) } }
        defer { if Self.waiting.isEmpty { Self.free += 1 } else { Self.waiting.removeFirst().resume() } }
        try await function()
    }
}

extension Trait where Self == TakingTurns {
    static var takingTurns: Self { Self() }
}

extension DownloadManager {
    static func forTests(_ client: APIClient, root: URL = FileManager.default.temporaryDirectory.appending(path: "cabs-downloads-\(UUID().uuidString)")) -> DownloadManager {
        DownloadManager(client: client, root: root, configuration: .default)
    }

    /// Puts `books` into `root` as finished downloads, each a minute of silence.
    static func storeSilence(for books: [LibraryItem], in root: URL) throws {
        let downloads = try books.map { book in
            let folder = root.appending(path: book.id, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: try TestMP3.file(seconds: 60, frames: []), to: folder.appending(path: "1.mp3"))
            let track = Download.Track(index: 1, startOffset: 0, duration: 60, path: "", fileName: "1.mp3", size: nil, isDone: true)
            return Download(entry: MediaEntry(item: book, episode: nil), chapters: [], duration: 60, folder: book.id, tracks: [track])
        }
        try JSONEncoder().encode(downloads).write(to: root.appending(path: "downloads.json"))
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

        downloads.network = .init()
        #expect(downloads.state(of: waiting.id) == .downloading(fraction: 0))
        downloads.network = .init(isExpensive: true)
        #expect(downloads.state(of: waiting.id) == .waiting(.wifi))
        #expect(downloads.state(of: done.id) == .done)
    }

    /// Downloads use Wi-Fi, mobile data and hotspots too when Settings allows it, and never
    /// Low Data Mode; a waiting one says what it waits for.
    @Test func whatHoldsDownloadsBack() {
        typealias Network = DownloadManager.Network
        let wifi = Network(), cellular = Network(isExpensive: true), offline = Network(isOnline: false)
        let lowDataWiFi = Network(isConstrained: true), lowDataCellular = Network(isExpensive: true, isConstrained: true)
        func wait(_ network: Network, overCellular: Bool) -> DownloadManager.Wait? {
            DownloadManager.wait(on: network, overCellular: overCellular)
        }

        #expect(wait(wifi, overCellular: false) == nil)
        #expect(wait(cellular, overCellular: false) == .wifi)
        #expect(wait(offline, overCellular: false) == .wifi)
        #expect(wait(lowDataWiFi, overCellular: false) == .lowDataMode)
        #expect(wait(lowDataCellular, overCellular: false) == .wifi)

        #expect(wait(wifi, overCellular: true) == nil)
        #expect(wait(cellular, overCellular: true) == nil)
        #expect(wait(offline, overCellular: true) == .connection)
        #expect(wait(lowDataWiFi, overCellular: true) == .lowDataMode)
        #expect(wait(lowDataCellular, overCellular: true) == .lowDataMode)
    }

    /// A file's request fixes the networks it may use, so switching downloads over cellular on
    /// asks again for each file on its way, now on mobile data too, and switching it off asks
    /// for them on Wi-Fi only. The choice is kept.
    @Test func switchingCellularAsksAgainForFilesOnTheirWay() async throws {
        let book = try Fixture.decode(LibraryItem.self, "book-expanded")
        let item = try Fixture.data("book-expanded")
        let server = StubServer { request in
            switch request.url?.path() {
            case "/api/authorize": return (200, StubServer.json(["user": ["permissions": ["download": true, "delete": true]]]))
            case "/api/items/\(book.id)": return (200, item)
            default: return (404, Data())
            }
        }
        let suite = "cabs-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appending(path: "cabs-downloads-\(UUID().uuidString)")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeldFiles.self]
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let downloads = DownloadManager(client: client, root: root, configuration: configuration, defaults: defaults)
        defer {
            downloads.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        func held(onMobileData: Bool) async throws -> Bool {
            try await HeldFiles.wait { $0.count == 3 && $0.allSatisfy { $0.allowsExpensiveNetworkAccess == onMobileData } }
        }

        try await downloads.download(book)
        #expect(try await held(onMobileData: false))

        downloads.overCellular = true
        #expect(try await held(onMobileData: true))
        #expect(Set(HeldFiles.requests.compactMap { $0.url?.path() }).count == 3, "each file once")
        #expect(HeldFiles.requests.allSatisfy { !$0.allowsConstrainedNetworkAccess }, "never in Low Data Mode")
        #expect(defaults.bool(forKey: Preferences.downloadOverCellularKey))
        #expect(DownloadManager(client: client, root: root, configuration: .ephemeral, defaults: defaults).overCellular)

        downloads.overCellular = false
        #expect(try await held(onMobileData: false))
    }
}

/// Stands in for the network: holds each request it gets, unanswered, until it is cancelled,
/// as a download waiting for its network would be.
final class HeldFiles: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var held: [ObjectIdentifier: URLRequest] = [:]

    static var requests: [URLRequest] { lock.withLock { Array(held.values) } }

    /// Whether the held requests come to satisfy `condition` within five seconds.
    static func wait(for condition: @Sendable ([URLRequest]) -> Bool) async throws -> Bool {
        for _ in 0..<100 where !condition(requests) {
            try await Task.sleep(for: .milliseconds(50))
        }
        return condition(requests)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.lock.withLock { Self.held[ObjectIdentifier(self)] = request } }
    override func stopLoading() { Self.lock.withLock { Self.held[ObjectIdentifier(self)] = nil } }
}

/// Stands in for the server's files: answers each request with a minute of silence.
final class SilentFiles: URLProtocol, @unchecked Sendable {
    private static let minute = try! Data(contentsOf: TestMP3.file(seconds: 60, frames: []))

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.minute)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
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
            return (503, Data())
        }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let outbox = ProgressOutbox(fileURL: nil)
        outbox.record(key, title: "Moby-Dick", startTime: 0, currentTime: 30, duration: 500, listened: 30)
        outbox.record(gone, title: "Deleted", startTime: 0, currentTime: 30, duration: 500, listened: 30)

        await outbox.flush(client: client, deviceID: "device-1")

        #expect(Array(outbox.pending.keys) == [key])
    }

    /// Every request to a server that doesn't answer takes half a minute to fail. So one is
    /// enough for all that waits, and for all who ask at the time.
    @Test func withoutAConnectionOneAttemptIsEnough() async {
        let server = StubServer { _ in throw URLError(.timedOut) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let outbox = ProgressOutbox(fileURL: nil), keys = ["item1", "item2", "item3"].map { ProgressKey(itemID: $0) }
        for key in keys { outbox.record(key, title: "Moby-Dick", startTime: 0, currentTime: 30, duration: 500, listened: 30) }

        let asking = (0..<3).map { _ in Task { await outbox.flush(client: client, deviceID: "device-1") } }
        for task in asking { await task.value }

        #expect(server.requests.count == 1)
        #expect(Set(outbox.pending.keys) == Set(keys))
    }

    /// More is listened to while a session is on its way: that follows in a request of its own,
    /// however many ask for it, and adds to the same session on the server.
    @Test func whatIsHeardWhileSendingFollows() async {
        let isAnswering = OSAllocatedUnfairLock(initialState: false)
        let server = StubServer { _ in
            while !isAnswering.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            return (200, Data("OK".utf8))
        }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let outbox = ProgressOutbox(fileURL: nil)
        outbox.record(key, title: "Moby-Dick", startTime: 0, currentTime: 15, duration: 500, listened: 15)
        let first = Task { await outbox.flush(client: client, deviceID: "device-1") }
        while server.requests.isEmpty { await Task.yield() }
        outbox.record(key, title: "Moby-Dick", startTime: 15, currentTime: 30, duration: 500, listened: 15)
        let later = (0..<3).map { _ in Task { await outbox.flush(client: client, deviceID: "device-1") } }
        for _ in 0..<20 { await Task.yield() }
        #expect(server.requests.count == 1, "one at a time")
        isAnswering.withLock { $0 = true }
        await first.value
        for task in later { await task.value }

        #expect(outbox.pending.isEmpty)
        outbox.record(key, title: "Moby-Dick", startTime: 30, currentTime: 45, duration: 500, listened: 15)
        await outbox.flush(client: client, deviceID: "device-1")
        let bodies = server.requests.compactMap(\.jsonBody)
        #expect(bodies.compactMap { $0["timeListening"] as? Double } == [15, 30, 45])
        #expect(Set(bodies.compactMap { $0["id"] as? String }).count == 1)

        outbox.beginSession(for: key)
        outbox.record(key, title: "Moby-Dick", startTime: 45, currentTime: 60, duration: 500, listened: 15)
        #expect(outbox.pending[key]?.timeListening == 15, "a session of its own")
    }

    @Test func remembersServerPositionsForOfflineStarts() async {
        let outbox = ProgressOutbox(fileURL: nil)
        let finished = ProgressKey(itemID: "done"), waiting = ProgressKey(itemID: "waiting")
        outbox.record(waiting, title: "Heard offline", startTime: 0, currentTime: 90, duration: 500, listened: 90)
        outbox.remember([
            key: MediaProgress(id: "p1", libraryItemId: "item1", episodeId: nil, duration: 500, progress: 0.4, currentTime: 200, isFinished: false, lastUpdate: 1, hideFromContinueListening: false),
            finished: MediaProgress(id: "p2", libraryItemId: "done", episodeId: nil, duration: 500, progress: 1, currentTime: 500, isFinished: true, lastUpdate: 1, hideFromContinueListening: false),
            waiting: MediaProgress(id: "p3", libraryItemId: "waiting", episodeId: nil, duration: 500, progress: 0.1, currentTime: 50, isFinished: false, lastUpdate: 1, hideFromContinueListening: false),
        ])
        #expect(outbox.startPosition(for: key) == 200)
        #expect(outbox.startPosition(for: finished) == nil, "finished items start over")
        #expect(outbox.finished == [finished])
        #expect(outbox.startPosition(for: ProgressKey(itemID: "never-started")) == nil)
        #expect(outbox.startPosition(for: waiting) == 90, "what the server hasn't heard is newer")
        #expect(Array(outbox.pending.keys) == [waiting], "remembering is not something to send")

        outbox.note(key, currentTime: 230)
        #expect(outbox.startPosition(for: key) == 230, "where the player got to wins")
        #expect(Array(outbox.pending.keys) == [waiting])

        let server = StubServer { _ in (200, Data("OK".utf8)) }
        await outbox.flush(client: APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport), deviceID: "device-1")
        #expect(outbox.pending.isEmpty)
        #expect(outbox.startPosition(for: waiting) == 90, "still true once the server knows")
    }

    /// Heard to the end without the server, which for now has an older place, and then again
    /// from the start.
    @Test func theEndCountsBeforeTheServerKnows() {
        let outbox = ProgressOutbox(fileURL: nil)
        let old = [key: MediaProgress(id: "p1", libraryItemId: "item1", episodeId: nil, duration: 500, progress: 0.4, currentTime: 200, isFinished: false, lastUpdate: 1, hideFromContinueListening: false)]
        outbox.remember(old)
        outbox.note(key, currentTime: nil)
        outbox.record(key, title: "Moby-Dick", startTime: 200, currentTime: 500, duration: 500, listened: 300)
        outbox.remember(old)
        #expect(outbox.finished == [key])
        #expect(outbox.startPosition(for: key) == nil)
        #expect(outbox.pending[key]?.currentTime == 500, "the server still has to hear it")

        outbox.note(key, currentTime: 20)
        outbox.record(key, title: "Moby-Dick", startTime: 0, currentTime: 20, duration: 500, listened: 20)
        outbox.remember([key: MediaProgress(id: "p1", libraryItemId: "item1", episodeId: nil, duration: 500, progress: 1, currentTime: 500, isFinished: true, lastUpdate: 2, hideFromContinueListening: false)])
        #expect(outbox.finished.isEmpty)
        #expect(outbox.startPosition(for: key) == 20)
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

/// Downloads played with a stub for the server. The audio is a minute of silence.
@MainActor
@Suite(.takingTurns) struct DownloadPlaybackTests {
    let books: [LibraryItem]
    let root = FileManager.default.temporaryDirectory.appending(path: "cabs-downloads-\(UUID().uuidString)")
    /// Switched off, the server is silent: a request ends when it is given up, as URLSession's
    /// do, or once the test lets it time out.
    enum Connection { case on, silent, timedOut }
    let connection = OSAllocatedUnfairLock(initialState: Connection.on)

    /// The first two books of the fixture, both downloaded.
    init() throws {
        books = Array(try Fixture.decode(ItemsPage.self, "items-page").results.prefix(2))
        try DownloadManager.storeSilence(for: books, in: root)
    }

    /// A server that opens a session at 0:05 for each book and takes whatever it is told.
    func server() -> StubServer {
        StubServer { [connection] request in
            while connection.withLock({ $0 }) == .silent {
                do { try await Task.sleep(for: .milliseconds(10)) } catch { throw URLError(.cancelled) }
            }
            if connection.withLock({ $0 }) == .timedOut { throw URLError(.timedOut) }
            let path = request.url?.pathComponents ?? []
            guard path.last == "play" else { return (200, Data("OK".utf8)) }
            return (200, StubServer.json([
                "id": "session-\(path[3])", "libraryItemId": path[3], "displayTitle": "A book", "duration": 60, "currentTime": 5,
                "chapters": [], "audioTracks": [], "playMethod": 0,
            ] as [String: Any]))
        }
    }

    func player(_ server: StubServer, outbox: ProgressOutbox = ProgressOutbox(fileURL: nil)) -> Player {
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let player = Player.forTests(client, downloads: DownloadManager.forTests(client, root: root), outbox: outbox)
        player.serverPatience = .milliseconds(200)
        return player
    }

    /// Plays `book` while the server is silent. If that waited for an answer, it wouldn't start.
    func playWithoutAnAnswer(_ book: LibraryItem, in player: Player) async throws {
        Task { await player.play(book) }
        for _ in 0..<500 where !(player.isCurrent(book) && player.isPlaying) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(player.isCurrent(book) && player.isPlaying, "waits for the server")
    }

    /// A server that is switched off refuses nothing: its requests just wait. A download
    /// doesn't wait with them.
    @Test func aDownloadPlaysAloneWhenTheServerDoesNotAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let key = ProgressKey(itemID: books[0].id)
        let outbox = ProgressOutbox(fileURL: nil)
        outbox.note(key, currentTime: 20)
        let player = player(server(), outbox: outbox)
        connection.withLock { $0 = .silent }

        try await playWithoutAnAnswer(books[0], in: player)

        #expect(player.errorMessage == nil)
        #expect(player.loaded?.isLocal == true)
        #expect(abs(player.currentTime - 20) < 1, "starts where this device last knew it to be")
        try await player.listen()
        player.pause()
        connection.withLock { $0 = .timedOut }
        await player.catchUp()?.value
        #expect((outbox.pending[key]?.timeListening ?? 0) > 0, "the listening waits for the server")
        await player.stop()
    }

    /// When a sync can't reach the server, the outbox can't either, and isn't tried.
    @Test func aSyncThatFailsIsKeptForLater() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let key = ProgressKey(itemID: books[0].id), server = server(), outbox = ProgressOutbox(fileURL: nil)
        let player = player(server, outbox: outbox)
        player.serverPatience = .seconds(3)
        await player.play(books[0])
        try await player.listen()
        connection.withLock { $0 = .timedOut }
        player.pause()

        for _ in 0..<80 where outbox.pending[key] == nil { try await Task.sleep(for: .milliseconds(100)) }
        try await Task.sleep(for: .milliseconds(300))
        #expect((outbox.pending[key]?.timeListening ?? 0) > 0)
        #expect(server.requests(to: "/api/session/local").isEmpty)
        connection.withLock { $0 = .on }
        await player.stop()
    }

    /// The server goes away while a book plays. The next download plays without waiting for
    /// the first one's session to close, and where the first one stopped is kept for later.
    @Test func theNextDownloadDoesNotWaitForTheLastSessionToClose() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = ProgressKey(itemID: books[0].id)
        let server = server(), outbox = ProgressOutbox(fileURL: nil)
        let player = player(server, outbox: outbox)
        await player.play(books[0])
        #expect(abs(player.currentTime - 5) < 1, "starts where the server says")
        try await player.listen()
        connection.withLock { $0 = .silent }

        try await playWithoutAnAnswer(books[1], in: player)

        #expect(outbox.pending[first] == nil, "the first book's session is still being closed")
        connection.withLock { $0 = .timedOut }
        for _ in 0..<80 where outbox.pending[first] == nil { try await Task.sleep(for: .milliseconds(100)) }
        #expect((outbox.pending[first]?.timeListening ?? 0) > 0)
        #expect(server.requests(to: "/api/session/session-\(books[0].id)/close").count == 1)
        await player.stop()
    }

    /// The server goes away while a book plays, and its syncs wait unanswered. Marked as
    /// played, the book leaves the player at once, and the next download plays.
    @Test func markingPlayedAndPlayingTheNextDoNotWaitForTheServer() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let player = player(server())
        await player.play(books[0])
        player.queue.add(books[1], episode: nil, at: .last, playing: player.currentKey)
        connection.withLock { $0 = .silent }
        player.pause() // a sync the server never answers
        player.resume()

        player.markPlayed(ProgressKey(itemID: books[0].id))
        await Task.yield()
        #expect(player.loaded == nil, "still in the player")
        try await playWithoutAnAnswer(books[1], in: player)

        #expect(player.queue.entries.map(\.item.id) == [books[1].id])
        connection.withLock { $0 = .timedOut }
        await player.stop()
    }

    /// A book starts as a stream and is on the device a little later. When the stream has failed
    /// by then, playing again carries on from the download, where the stream stopped. If it waits
    /// for a server that can't be reached, it does so by itself.
    @Test(arguments: [false, true]) func aStreamCarriesOnFromItsDownload(waits: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "cabs-downloads-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: self.root)
        }
        let book = try Fixture.decode(LibraryItem.self, "book-expanded")
        let item = try Fixture.data("book-expanded"), session = try Fixture.data("play-session")
        // The server's address is a folder that doesn't exist: the stub answers the requests,
        // and the session's audio, which AVPlayer fetches by itself, is nowhere.
        let address = URL(filePath: "/nowhere", directoryHint: .isDirectory)
        let server = StubServer { request in
            if waits, request.httpMethod == "HEAD" { throw URLError(.cannotConnectToHost) }
            return switch request.url?.path().dropFirst(address.path().count) {
            case "api/authorize": (200, StubServer.json(["user": ["permissions": ["download": true, "delete": true]]]))
            case "api/items/\(book.id)": (200, item)
            case "api/items/\(book.id)/play": (200, session)
            default: (200, Data("OK".utf8))
            }
        }
        var credentials = server.credentials()
        credentials.serverURL = address
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(), transport: server.transport)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SilentFiles.self]
        let downloads = DownloadManager(client: client, root: root, configuration: configuration)
        defer { downloads.stop() }
        let player = Player.forTests(client, downloads: downloads)
        player.serverPatience = .milliseconds(200)

        await player.play(book)
        #expect(player.loaded?.isLocal == false)
        for _ in 0..<100 where player.errorMessage == nil && !(waits && player.isBuffering) { try await Task.sleep(for: .milliseconds(50)) }
        #expect((player.errorMessage == nil) == waits)
        #expect(player.isPlaying == waits)

        try await downloads.download(book)
        for _ in 0..<100 where downloads.state(of: ProgressKey(itemID: book.id)) != .done { try await Task.sleep(for: .milliseconds(50)) }
        if !waits {
            player.errorMessage = nil
            player.resume()
        }
        for _ in 0..<100 where player.currentTime < 60.3 { try await Task.sleep(for: .milliseconds(50)) }

        #expect(player.loaded?.isLocal == true)
        #expect(player.isPlaying)
        #expect(player.errorMessage == nil)
        #expect((60.3...65).contains(player.currentTime), "plays on from 1:00, where the stream stopped: \(player.currentTime)")
        await player.stop()
    }

    /// A download that can't be played says so.
    @Test func aDamagedDownloadSaysSo() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("not audio".utf8).write(to: root.appending(path: "\(books[0].id)/1.mp3"))
        let player = player(server())
        await player.play(books[0])
        for _ in 0..<100 where player.errorMessage == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(player.errorMessage != nil)
        #expect(player.loaded?.isLocal == true && !player.isPlaying)
        await player.stop()
    }

    /// With a server that answers, it hears where one book stopped before it opens the next.
    @Test func theServerHearsTheLastBookStopBeforeItOpensTheNext() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let server = server()
        let player = player(server)
        player.serverPatience = .seconds(3)
        await player.play(books[0])
        await player.play(books[1])
        await player.stop()

        // Now Playing asks for the covers alongside, and the player for the progress on each.
        #expect(server.requests.compactMap { $0.url?.path() }.filter { !$0.hasSuffix("/cover") && !$0.hasPrefix("/api/me/progress/") } == [
            "/api/items/\(books[0].id)/play", "/api/session/session-\(books[0].id)/close",
            "/api/items/\(books[1].id)/play", "/api/session/session-\(books[1].id)/close",
        ])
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
        outbox.remember(try await client.mediaProgress())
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

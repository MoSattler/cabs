import Foundation
import os
import Testing
@testable import CabsKit

/// Books played as streams, whose audio AVPlayer fetches from the server by itself.
@MainActor
@Suite struct StreamTests {
    private let books: [LibraryItem]
    /// Stands for the server's address.
    private let root = FileManager.default.temporaryDirectory.appending(path: "cabs-streams-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let sessions = OSAllocatedUnfairLock(initialState: 0)

    init() throws {
        books = Array(try Fixture.decode(ItemsPage.self, "items-page").results.prefix(4))
        try FileManager.default.createDirectory(at: root.appending(path: "audio"), withIntermediateDirectories: true)
    }

    /// A server that has every book, in two files of a minute each, at 0:05. Its audio has an
    /// address of its own for each session.
    private func server() throws -> StubServer {
        let minute = try Data(contentsOf: TestMP3.file(seconds: 60, frames: []))
        return StubServer { [sessions, root] request in
            let path = request.url?.pathComponents.suffix(2) ?? []
            guard path.last == "play", let book = path.first else { return (200, Data("OK".utf8)) }
            let id = sessions.withLock { $0 += 1; return "session-\($0)" }
            for folder in ["audio", "refused"] { try? minute.write(to: root.appending(path: "\(folder)/\(id).mp3")) }
            return (200, StubServer.json([
                "id": id, "libraryItemId": book, "displayTitle": "A book", "duration": 120, "currentTime": 5, "chapters": [], "playMethod": 2,
                "audioTracks": [0, 1].map { ["index": $0 + 1, "startOffset": $0 * 60, "duration": 60, "contentUrl": "/audio/\(id).mp3"] },
            ] as [String: Any]))
        }
    }

    private func refuseAudio(_ refuses: Bool = true) throws {
        let audio = root.appending(path: "audio"), refused = root.appending(path: "refused")
        try FileManager.default.moveItem(at: refuses ? audio : refused, to: refuses ? refused : audio)
    }

    private func player(_ server: StubServer, at address: URL? = nil, downloads: URL? = nil) -> Player {
        var credentials = server.credentials()
        credentials.serverURL = address ?? root
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(), transport: server.transport)
        return Player.forTests(client, downloads: downloads.map { DownloadManager.forTests(client, root: $0) })
    }

    /// Waits for something that has to happen soon.
    private func until(_ what: Comment, _ isTrue: () -> Bool) async throws {
        for _ in 0..<100 where !isTrue() { try await Task.sleep(for: .milliseconds(30)) }
        try #require(isTrue(), what)
    }

    /// The places the server was told, through sessions or without.
    private func places(_ server: StubServer) -> [Double] {
        server.requests.compactMap { $0.jsonBody?["currentTime"] as? Double }
    }

    /// AVPlayer never says that it got to its place in audio that fails. Nothing waits for that.
    @Test func aStreamPlaysAfterOthersFailed() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let player = player(try server())
        await player.play(books[0])
        try await until("the first plays") { player.currentTime > 5.2 }

        try refuseAudio()
        for book in books[1...2] {
            Task { await player.play(book) }
            try await until("\(book.title) says that it can't be played") { player.isCurrent(book) && player.errorMessage != nil && !player.isLoading }
            #expect(!player.isPlaying)
        }
        try refuseAudio(false)
        Task { await player.play(books[3]) }

        try await until("the next one plays") { player.isCurrent(books[3]) && player.currentTime > 5.2 }
        #expect(player.errorMessage == nil)
        await player.stop()
    }

    /// The place in audio that doesn't load is the one it was to start from, on this device and
    /// on the server. Play tries again, also with the message still on the screen.
    @Test func aStreamThatFailsKeepsItsPlace() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try server(), player = player(server)
        await player.play(books[0])
        try await until("the first plays") { player.currentTime > 5.2 }
        try refuseAudio()
        Task { await player.play(books[1]) }
        try await until("it can't be played") { player.isCurrent(books[1]) && player.errorMessage != nil }
        let told = places(server).count
        #expect(player.currentTime == 5)

        for _ in 0..<2 {
            player.resume()
            #expect(player.isPlaying)
            try await until("it can't be played again") { !player.isPlaying }
            #expect(player.currentTime == 5)
        }
        #expect(places(server).dropFirst(told).allSatisfy { $0 == 5 }, "\(places(server))")
        try refuseAudio(false)
        player.resume()

        try await until("it plays") { player.isPlaying && player.currentTime > 5.2 }
        #expect(player.currentTime < 8)
        #expect(server.requests.count { $0.url?.lastPathComponent == "play" } == 2, "in the session it had")
        await player.stop()
    }

    /// What failed is fetched again on Play, not by moving in it. A drag that was waiting for it
    /// can go on.
    @Test func movingInAStreamThatFailedOnlyMoves() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try server(), player = player(server)
        await player.play(books[0])
        try await until("the first plays") { player.currentTime > 5.2 }
        try refuseAudio()
        var isWaiting = true
        Task { await player.skip(by: 10) }
        Task { await player.scrub(to: 80); isWaiting = false }
        try await until("the other file can't be played") { player.errorMessage != nil && !isWaiting }
        #expect(player.currentTime == 80)
        player.errorMessage = nil

        await player.seek(to: 20)
        await player.skip(by: 10)

        try await Task.sleep(for: .milliseconds(300))
        #expect(player.currentTime == 30)
        #expect(player.errorMessage == nil)
        try refuseAudio(false)
        player.resume()
        try await until("it plays from there") { player.isPlaying && player.currentTime > 30.2 }
        await player.stop()
    }

    /// Heard to its end, a stream plays again from the server. Its download, which was still under
    /// way, isn't needed any more until then.
    @Test func aStreamStartsOverAfterItsEnd() async throws {
        let device = FileManager.default.temporaryDirectory.appending(path: "cabs-downloads-\(UUID().uuidString)")
        defer { for folder in [root, device] { try? FileManager.default.removeItem(at: folder) } }
        let track = DownloadManager.Download.Track(index: 1, startOffset: 0, duration: 120, path: "", fileName: "1.mp3", size: 100, isDone: false)
        let download = DownloadManager.Download(entry: MediaEntry(item: books[0], episode: nil), chapters: [], duration: 120, folder: "book", tracks: [track])
        try FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        try JSONEncoder().encode([download]).write(to: device.appending(path: "downloads.json"))
        let player = player(try server(), downloads: device)
        await player.play(books[0])
        #expect(player.downloads.state(of: download.id) != .none)

        await player.seek(to: 119)
        try await until("it ends") { player.queue.entries.isEmpty }
        #expect(!player.isPlaying)
        #expect(player.downloads.state(of: download.id) == .none)
        player.resume()

        try await until("it starts over") { player.isPlaying && (0.2..<3).contains(player.currentTime) }
        #expect(player.queue.entries.map(\.id) == [download.id])
        #expect(player.errorMessage == nil)
        await player.stop()
    }

    /// Audio that never arrives doesn't fail either. Meanwhile it can be paused and moved in, and
    /// anything else plays.
    @Test func aSilentServerHoldsNothingUp() async throws {
        let device = FileManager.default.temporaryDirectory.appending(path: "cabs-downloads-\(UUID().uuidString)")
        defer { for folder in [root, device] { try? FileManager.default.removeItem(at: folder) } }
        try DownloadManager.storeSilence(for: [books[0]], in: device)
        let silent = try SilentAddress()
        defer { silent.close() }
        let server = try server(), player = player(server, at: silent.url, downloads: device)
        await player.play(books[0])
        try await until("the download plays") { player.currentTime > 5.2 }

        Task { await player.play(books[1]) }
        try await until("it waits for the audio") { player.isCurrent(books[1]) && player.isBuffering && !player.isLoading }
        for _ in 0..<2 { Task { await player.skip(by: 10) } }
        try await until("it is moved") { player.currentTime == 25 }
        player.pause()
        #expect(!player.isAwaitingAudio)
        try await until("the server hears the place") { places(server).last == 25 }
        #expect(server.requests.last { $0.jsonBody?["currentTime"] != nil }?.jsonBody?["timeListened"] as? Double == 0, "waiting isn't listening")

        Task { await player.play(books[1], from: 80) }
        try await until("it goes on in the other file") { player.currentTime == 80 && player.isPlaying && !player.isLoading }
        try await Task.sleep(for: .milliseconds(300))
        #expect(player.currentTime == 80, "the place is the last one asked for, until its audio is there")
        var isWaiting = true
        Task { await player.scrub(to: 90); isWaiting = false }
        try await until("it is dragged") { player.currentTime == 90 }
        Task { await player.play(books[0]) }
        try await until("the download plays again") { player.isCurrent(books[0]) && player.currentTime > 5.2 && player.isPlaying }
        #expect(!isWaiting, "a drag that was waiting can go on")
        await player.stop()
    }
}

/// An address on this Mac that takes requests and never answers them.
private struct SilentAddress {
    let url: URL
    private let socket: Int32

    init() throws {
        socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let isListening = withUnsafeMutablePointer(to: &address) { [socket] in
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, length) == 0 && listen(socket, 16) == 0 && getsockname(socket, $0, &length) == 0 }
        }
        try #require(isListening)
        url = try #require(URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/"))
    }

    func close() { Darwin.close(socket) }
}

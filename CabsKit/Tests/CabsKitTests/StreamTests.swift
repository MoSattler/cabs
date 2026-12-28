import AVFoundation
import Foundation
import os
import Testing
@testable import CabsKit

/// Books played as streams, whose audio AVPlayer fetches from the server by itself.
@MainActor
@Suite(.takingTurns) struct StreamTests {
    private let books: [LibraryItem]
    /// Stands for the server's address.
    private let root = FileManager.default.temporaryDirectory.appending(path: "cabs-streams-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let sessions = OSAllocatedUnfairLock(initialState: 0)
    /// The last of the sessions that the server doesn't have any more.
    private let forgotten = OSAllocatedUnfairLock(initialState: 0)
    private let mood = OSAllocatedUnfairLock(initialState: Mood.well)

    /// How the server takes requests. It can be out of reach, keep questions about its sessions
    /// waiting until they fail, or only take its time with new sessions, refuse them, or have no
    /// audio for them.
    private enum Mood { case well, down, silent, slow, refusing, withoutAudio }

    init() throws {
        books = Array(try Fixture.decode(ItemsPage.self, "items-page").results.prefix(4))
        try FileManager.default.createDirectory(at: root.appending(path: "audio"), withIntermediateDirectories: true)
    }

    /// A server that has every book, in two files of a minute each, at 0:05. Its audio has an
    /// address of its own for each session.
    private func server() throws -> StubServer {
        let minute = try Data(contentsOf: TestMP3.file(seconds: 60, frames: []))
        return StubServer { [sessions, forgotten, mood, root] request in
            if request.httpMethod == "HEAD", mood.withLock(\.self) == .silent {
                while mood.withLock(\.self) == .silent { try await Task.sleep(for: .milliseconds(10)) }
                throw URLError(.timedOut)
            }
            if mood.withLock(\.self) == .down { throw URLError(.cannotConnectToHost) }
            let path = request.url?.pathComponents.suffix(2) ?? []
            guard path.last == "play", let book = path.first else {
                let session = path.lazy.compactMap { Int($0.trimmingPrefix("session-")) }.first
                return session.map { $0 <= forgotten.withLock(\.self) } == true ? (404, Data("Not Found".utf8)) : (200, Data("OK".utf8))
            }
            while mood.withLock(\.self) == .slow { try await Task.sleep(for: .milliseconds(10)) }
            if mood.withLock(\.self) == .refusing { return (500, Data()) }
            let id = sessions.withLock { $0 += 1; return "session-\($0)" }
            let files = mood.withLock(\.self) == .withoutAudio ? [] : [0, 1]
            for folder in ["audio", "refused"] { for file in files { try? minute.write(to: root.appending(path: "\(folder)/\(id).\(file).mp3")) } }
            return (200, StubServer.json([
                "id": id, "libraryItemId": book, "displayTitle": "A book", "duration": 120, "currentTime": 5, "chapters": [], "playMethod": 2,
                "audioTracks": files.map { ["index": $0 + 1, "startOffset": $0 * 60, "duration": 60, "contentUrl": "/audio/\(id).\($0).mp3"] },
            ] as [String: Any]))
        }
    }

    private func refuseAudio(_ refuses: Bool = true) throws {
        let audio = root.appending(path: "audio"), refused = root.appending(path: "refused")
        try FileManager.default.moveItem(at: refuses ? audio : refused, to: refuses ? refused : audio)
    }

    /// The server restarts: it has none of its sessions any more, and no audio for them.
    private func restart() throws {
        forgotten.withLock { [sessions] in $0 = sessions.withLock(\.self) }
        for file in try FileManager.default.contentsOfDirectory(at: root.appending(path: "audio"), includingPropertiesForKeys: nil) {
            try FileManager.default.removeItem(at: file)
        }
    }

    private func player(_ server: StubServer, at address: URL? = nil, downloads: URL? = nil) -> Player {
        var credentials = server.credentials()
        credentials.serverURL = address ?? root
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(), transport: server.transport)
        return Player.forTests(client, downloads: downloads.map { DownloadManager.forTests(client, root: $0) })
    }

    /// Waits for something that has to happen soon. On a busy Mac, audio can take seconds to start.
    private func until(_ what: Comment, within seconds: Double = 9, _ isTrue: () -> Bool) async throws {
        let start = Date()
        while !isTrue(), -start.timeIntervalSinceNow < seconds { try await Task.sleep(for: .milliseconds(30)) }
        try #require(isTrue(), what)
    }

    /// Waits until it plays on from `place`, and nowhere ahead of it.
    private func plays(_ player: Player, from place: Double) async throws {
        let start = Date()
        try await until("it plays from there") { player.isPlaying && player.currentTime > place + 0.2 }
        #expect(player.currentTime - place < -start.timeIntervalSinceNow)
    }

    /// What the server was asked, in short: "play", "session-1" for whether it has that session,
    /// "session-1 sync".
    private func asked(_ server: StubServer) -> [String] {
        server.requests.compactMap {
            let path = $0.url?.pathComponents ?? []
            if path.last == "play" { return "play" }
            return path.firstIndex { $0.hasPrefix("session-") }.map { path[$0...].joined(separator: " ") }
        }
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

        try await plays(player, from: 5)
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

    /// After a restart the server has neither the session nor its audio. The stream goes on in a new
    /// session, by itself while it plays, else on Play, and the server first hears where it is.
    @Test func aStreamGoesOnAfterTheServerRestarted() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try server(), player = player(server)
        player.serverPatience = .seconds(30)
        await player.play(books[0])
        try await until("it plays") { player.currentTime > 5.2 }
        #expect(asked(server) == ["play"])

        try restart()
        Task { await player.seek(to: 80) }
        try await plays(player, from: 80)
        #expect(player.errorMessage == nil)
        let opened = try #require(server.requests.lastIndex { $0.url?.lastPathComponent == "play" })
        #expect(server.requests[..<opened].last { $0.jsonBody?["currentTime"] != nil }?.jsonBody?["currentTime"] as? Double == 80)

        player.pause()
        try restart()
        try refuseAudio()
        Task { await player.seek(to: 20) }
        try await until("it can't be played") { player.errorMessage != nil && !player.isLoading }
        player.errorMessage = nil
        try refuseAudio(false)
        #expect(!player.isPlaying)
        try restart()
        player.resume()
        try await plays(player, from: 20)
        #expect(player.errorMessage == nil)
        player.pause()
        try await until("the server hears of it in the new session") { asked(server).last == "session-\(sessions.withLock(\.self)) sync" }
        #expect(try #require(places(server).last) > 20.1)
        await player.stop()
    }

    /// Play fetches the audio of the old session while the new one is still on its way, and fails.
    /// That doesn't open another: the server would close the first.
    @Test func aStreamGetsOneNewSession() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try server(), player = player(server)
        await player.play(books[0])
        try await until("it plays") { player.currentTime > 5.2 }

        try restart()
        mood.withLock { $0 = .slow }
        Task { await player.seek(to: 80) }
        try await until("a new session is on its way") { asked(server).last == "play" && player.isLoading }
        player.pause()
        player.resume()
        try await until("the server is asked about the old one again") { asked(server).last == "session-1" }
        mood.withLock { $0 = .well }
        try await plays(player, from: 80)
        #expect(asked(server).filter { $0 == "play" }.count == 2)
        #expect(player.errorMessage == nil)
        await player.stop()
    }

    /// Audio that fails because the server can't be reached is fetched again once it is back, from
    /// the same place. Nothing has to be pressed.
    @Test func aStreamWaitsForAServerOutOfReach() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try server(), player = player(server)
        player.serverPatience = .milliseconds(500)
        await player.play(books[0], from: 80)
        try await until("it plays") { player.currentTime > 80.2 }

        mood.withLock { $0 = .silent }
        let file = root.appending(path: "audio/session-1.0.mp3"), away = root.appending(path: "away.mp3")
        try FileManager.default.moveItem(at: file, to: away)
        Task { await player.seek(to: 10) }
        try await until("its audio has failed, and no other file plays") { player.avPlayer.items().isEmpty }
        player.avPlayer.pause() // without a file, it doesn't always say that it waits
        mood.withLock { $0 = .down }
        try await Task.sleep(for: .milliseconds(800))
        #expect(player.isBuffering)
        #expect(player.currentTime == 10)
        #expect(player.errorMessage == nil)

        try FileManager.default.moveItem(at: away, to: file)
        mood.withLock { $0 = .well }
        try await plays(player, from: 10)
        #expect(!player.isAwaitingAudio)
        #expect(asked(server).filter { $0 == "play" } == ["play"], "it still has its session")
        await player.stop()
    }

    /// AVPlayer may wait without a word for audio that isn't there any more. So when it is late the
    /// server is asked whether it still has the session, again and again while it can't be reached.
    @Test func aStreamThatWaitsGetsANewSession() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let silent = try SilentAddress()
        defer { silent.close() }
        let server = try server(), player = player(server, at: silent.url)
        player.serverPatience = .milliseconds(50)
        await player.play(books[0])
        try await until("it waits, in the session it has") { player.isBuffering && asked(server) == ["play", "session-1"] }
        let item = player.avPlayer.currentItem
        try await until("the server has answered for long") { asked(server).count > 15 }
        #expect(player.avPlayer.currentItem === item, "a file can take long to open")

        player.pause()
        mood.withLock { $0 = .down }
        player.resume()
        player.avPlayer.pause() // it can say so for a second after changes in quick succession
        let questions = asked(server).count
        try await until("the server is asked again") { asked(server).count > questions + 2 }
        #expect(player.isBuffering)
        try restart()
        mood.withLock { $0 = .well }
        try await until("it waits in a new session") { asked(server).suffix(2) == ["play", "session-2"] }
        #expect((player.avPlayer.currentItem?.asset as? AVURLAsset)?.url.lastPathComponent == "session-2.0.mp3")
        #expect(player.isBuffering)
        #expect(player.currentTime == 5)
        #expect(player.errorMessage == nil)

        player.pause()
        try restart()
        mood.withLock { $0 = .refusing }
        player.resume()
        try await until("there is no new session") { player.errorMessage != nil }
        #expect(!player.isPlaying)
        #expect(player.currentTime == 5)
        player.errorMessage = nil
        mood.withLock { $0 = .well }
        player.resume()
        try await until("Play opens one") { asked(server).suffix(2) == ["play", "session-3"] }
        #expect(player.isBuffering)

        player.pause()
        player.resume()
        await player.stop() // before the player hears that it waits
        #expect(asked(server).last == "session-3 close")
        #expect(player.errorMessage == nil)
    }

    enum Outage: CaseIterable { case short, long, restart }

    /// Moved beyond what it has fetched while the server can't be reached, AVPlayer says that it
    /// plays, and its clock runs on in silence. That is waiting too: the place stays, and the audio
    /// goes on from there once the server is back, in a new session if it was restarted. After a
    /// short outage AVPlayer mostly goes on by itself, without a word. If it doesn't, the audio is
    /// fetched again.
    @Test(arguments: Outage.allCases) func aStreamDoesNotRunOnInSilence(_ outage: Outage) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let address = try SilentAddress(), ready = OSAllocatedUnfairLock<Int?>(initialState: 40)
        defer { address.close() }
        address.send(try Data(contentsOf: TestMP3.file(seconds: 60, frames: []))) { [forgotten] request in
            request.contains("session-1.") && forgotten.withLock(\.self) == 1 ? nil : ready.withLock(\.self)
        }
        let server = try server(), player = player(server, at: address.url)
        func clock() -> Double { 60 + player.avPlayer.currentTime().seconds }
        player.serverPatience = .milliseconds(50)
        await player.play(books[0], from: 65)
        try await until("it plays") { player.currentTime > 65.2 }
        player.serverPatience = .milliseconds(1500)

        mood.withLock { $0 = .down }
        ready.withLock { $0 = nil }
        if outage == .restart { try restart() }
        var heard = clock() - 65
        let start = Date()
        await player.seek(to: 110)
        try await until("it waits, and AVPlayer knows that it has no audio") { player.isBuffering && player.avPlayer.currentItem?.isPlaybackBufferEmpty != false }
        heard -= start.timeIntervalSinceNow
        let place = player.currentTime
        #expect((110..<112).contains(place))
        if outage == .restart {
            try await Task.sleep(for: .milliseconds(500))
            player.pause()
            try await Task.sleep(for: .milliseconds(500))
            #expect(abs(player.currentTime - place) < 0.1)
            player.resume()
            try await until("it waits again") { player.isBuffering }
        }
        for _ in 0..<(outage == .short ? 1 : 90) {
            try #require(player.isBuffering)
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(abs(player.currentTime - place) < 0.1)

        ready.withLock { $0 = 60 }
        mood.withLock { $0 = .well }
        if outage == .short { try await until("it plays", within: 40) { player.currentTime > place + 0.2 } } else { try await plays(player, from: place) }
        try await until("it doesn't wait any more") { !player.isAwaitingAudio }
        #expect(player.errorMessage == nil)
        #expect(asked(server).filter { $0 == "play" }.count == (outage == .restart ? 2 : 1))
        heard += clock() - place
        await player.stop()
        let listened = server.requests.compactMap { ($0.jsonBody?["timeListened"] ?? $0.jsonBody?["timeListening"]) as? Double }.max() ?? 0
        #expect(listened < heard + 0.5, "silence isn't listening")
    }

    /// Now and then AVPlayer gives up on a file after a short outage. The audio is fetched again when
    /// nothing more of it has come for eleven answers of the server, and so on.
    @Test func aStreamThatGetsNothingMoreIsFetchedAgain() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let address = try SilentAddress(), isWhole = OSAllocatedUnfairLock(initialState: true)
        defer { address.close() }
        address.send(try Data(contentsOf: TestMP3.file(seconds: 60, frames: []))) { request in
            isWhole.withLock(\.self) || request.contains("bytes=0-") ? 40 : nil
        }
        let server = try server(), player = player(server, at: address.url)
        player.serverPatience = .milliseconds(100)
        await player.play(books[0], from: 65)
        try await until("it plays") { player.currentTime > 65.2 }

        isWhole.withLock { $0 = false }
        await player.seek(to: 110)
        for _ in 1...3 {
            let item = player.avPlayer.currentItem, questions = asked(server).count
            try await until("it is fetched again") { player.avPlayer.currentItem !== item }
            #expect((11..<20).contains(asked(server).count - questions))
        }
        isWhole.withLock { $0 = true }
        let place = player.currentTime
        #expect((110..<112).contains(place))
        try await plays(player, from: place)
        #expect(asked(server).filter { $0 == "play" } == ["play"], "it still has its session")
        #expect(player.errorMessage == nil)
        await player.stop()
    }

    /// In silence AVPlayer's clock runs on to the end of the file too. That finishes nothing, and the
    /// next file doesn't start: once there is audio, it goes on from its place, and to the real end.
    @Test(arguments: [58.0, 118]) func silenceEndsNothing(_ place: Double) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let address = try SilentAddress(), ready = OSAllocatedUnfairLock<Int?>(initialState: 40)
        defer { address.close() }
        address.send(try Data(contentsOf: TestMP3.file(seconds: 60, frames: []))) { request in
            ready.withLock(\.self) ?? (request.contains("bytes=0-") ? 40 : nil)
        }
        let server = try server(), player = player(server, at: address.url)
        player.serverPatience = .seconds(1)
        await player.play(books[0], from: place - 50)
        try await until("it plays") { player.currentTime > place - 49.8 }

        ready.withLock { $0 = nil }
        await player.seek(to: place)
        let questions = asked(server).count
        try await until("AVPlayer says that it's at the end, or waits", within: 20) { player.avPlayer.items().isEmpty || asked(server).count > questions + 7 }
        #expect(player.isBuffering)
        let stopped = player.currentTime
        #expect((place..<place + 1.5).contains(stopped))

        ready.withLock { $0 = 60 }
        try await plays(player, from: stopped)
        #expect(player.queue.entries.count == 1)
        if place < 60 {
            try await until("the next file plays") { player.currentTime > 60.2 }
        } else {
            try await until("it ends") { player.queue.entries.isEmpty }
        }
        #expect(player.errorMessage == nil)
        await player.stop()
    }

    /// As long as more of the audio comes, however slowly, it isn't fetched again.
    @Test func aSlowStreamIsLeftAlone() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let address = try SilentAddress(), isSlow = OSAllocatedUnfairLock(initialState: false)
        defer { address.close() }
        address.send(try Data(contentsOf: TestMP3.file(seconds: 60, frames: []))) { _ in
            if isSlow.withLock(\.self) { usleep(100_000) }
            return 40
        }
        let server = try server(), player = player(server, at: address.url)
        player.serverPatience = .milliseconds(150)
        await player.play(books[0], from: 98)
        try await until("it plays") { player.currentTime > 98.2 }

        isSlow.withLock { $0 = true }
        try await until("it has played what came at once") { player.isBuffering }
        let item = player.avPlayer.currentItem, questions = asked(server).count
        var fetched = item?.loadedTimeRanges, lastNews = questions
        try await until("the server has answered for long") {
            guard player.avPlayer.currentItem === item else { return true }
            if item?.loadedTimeRanges != fetched { (fetched, lastNews) = (item?.loadedTimeRanges, asked(server).count) }
            return asked(server).count > questions + 15
        }
        // Now and then AVPlayer's clock runs on ahead of the audio. What comes then is no news to it.
        #expect(player.avPlayer.currentItem === item || asked(server).count - lastNews > 5)
        await player.stop()
    }

    /// The server's answer about a session can be late. By then the audio may be there, or
    /// something else loads. Neither is taken away again.
    @Test func aLateAnswerTakesNothingAway() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let address = try SilentAddress(), hasAudio = OSAllocatedUnfairLock(initialState: false)
        defer { address.close() }
        address.send(try Data(contentsOf: TestMP3.file(seconds: 60, frames: []))) { _ in
            while !hasAudio.withLock(\.self) { usleep(10_000) }
            return 60
        }
        let server = try server(), player = player(server, at: address.url)
        player.serverPatience = .milliseconds(50)
        mood.withLock { $0 = .silent }
        await player.play(books[0])
        try await until("the server is asked") { asked(server).last == "session-1" }
        hasAudio.withLock { $0 = true }
        try await until("it plays") { player.currentTime > 5.2 }
        mood.withLock { $0 = .down }
        try await Task.sleep(for: .milliseconds(200))
        #expect(player.avPlayer.items().count == 2)

        hasAudio.withLock { $0 = false }
        mood.withLock { $0 = .silent }
        await player.play(books[1])
        try await until("the server is asked about another") { asked(server).last == "session-2" }
        player.serverPatience = .seconds(3)
        await player.play(books[2])
        mood.withLock { $0 = .down }
        try await Task.sleep(for: .milliseconds(200))
        #expect(player.isCurrent(books[2]) && player.isBuffering)
        #expect(player.avPlayer.items().count == 2)
        await player.stop()
    }

    /// A new session that comes when nothing plays from it any more is closed again. What was asked
    /// for meanwhile comes after it, or the server would close that one.
    @Test func aNewSessionDoesNotOutliveItsBook() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let silent = try SilentAddress()
        defer { silent.close() }
        let server = try server(), player = player(server, at: silent.url)
        player.serverPatience = .milliseconds(50)
        await player.play(books[0])

        try restart()
        mood.withLock { $0 = .slow }
        player.pause()
        player.resume()
        try await until("a new session is on its way") { asked(server).suffix(2) == ["session-1", "play"] }
        let next = Task { await player.play(books[1]) }
        try await until("another book is asked for") { player.loadingKey?.itemID == books[1].id }
        mood.withLock { $0 = .well }
        await next.value
        #expect(player.isCurrent(books[1]))
        #expect(asked(server).filter { $0 == "play" || $0.hasSuffix("close") } == ["play", "play", "session-2 close", "play"])

        try restart()
        mood.withLock { $0 = .slow }
        player.pause()
        player.resume()
        try await until("another is on its way") { asked(server).suffix(2) == ["session-3", "play"] }
        await player.stop()
        mood.withLock { $0 = .well }
        try await until("it is closed") { asked(server).last == "session-4 close" }
        #expect(player.loaded == nil)
        #expect(player.errorMessage == nil)
    }

    @Test func aSessionWithoutAudioIsClosed() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let server = try server(), player = player(server)
        mood.withLock { $0 = .withoutAudio }
        await player.play(books[0])
        #expect(player.loaded == nil)
        #expect(player.errorMessage == CabsError.unsupportedAudioFormat.errorDescription)
        #expect(asked(server) == ["play", "session-1 close"])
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

        try await until("it starts over") { player.isPlaying && (0.2..<60).contains(player.currentTime) }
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

/// An address on this Mac that takes requests and never answers them, unless it is told to `send`.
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

    /// Sends `audio`, a minute. What is `ready` for a request, in seconds from the start, comes at
    /// once, and the rest as fast as it plays. nil stands for audio that isn't there: a 404.
    func send(_ audio: Data, ready: @escaping @Sendable (_ request: String) -> Int?) {
        Thread.detachNewThread { [socket] in
            while case let connection = accept(socket, nil, nil), connection >= 0 {
                Thread.detachNewThread {
                    var on: Int32 = 1
                    setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                    Self.answer(on: connection, audio, ready)
                    Darwin.close(connection)
                }
            }
        }
    }

    private static func answer(on connection: Int32, _ audio: Data, _ ready: (String) -> Int?) {
        func write(_ data: Data) -> Bool { data.withUnsafeBytes { Darwin.send(connection, $0.baseAddress, $0.count, 0) } == data.count }
        var buffer = [UInt8](repeating: 0, count: 8192)
        while case let count = recv(connection, &buffer, buffer.count, 0), count > 0 {
            let request = String(decoding: buffer[..<count], as: UTF8.self)
            guard ready(request) != nil else {
                guard write(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8)) else { return }
                continue
            }
            let range = request.firstMatch(of: /bytes=(\d+)-(\d*)/)
            var next = range.flatMap { Int($0.1) } ?? 0
            let end = min(range.flatMap { Int($0.2) } ?? .max, audio.count - 1)
            guard write(Data("HTTP/1.1 206 Partial Content\r\nContent-Type: audio/mpeg\r\nAccept-Ranges: bytes\r\nContent-Range: bytes \(next)-\(end)/\(audio.count)\r\nContent-Length: \(end - next + 1)\r\n\r\n".utf8)) else { return }
            let second = audio.count / 60
            while next <= end, let ready = ready(request) {
                let piece = audio[next...min(next + second / 40, end)]
                guard write(piece) else { return }
                next += piece.count
                if next > second * ready { usleep(25_000) }
            }
            guard next > end else { return }
        }
    }
}

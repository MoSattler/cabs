import Foundation
import os
import Testing
@testable import CabsKit

/// Stands in for the server and keeps one account's progress on it, by the rules read in
/// Audiobookshelf 2.38.0 (`syncSession`, `closeSession`, `syncLocalSession`,
/// `MediaProgress.applyProgressUpdate`).
/// Every item is a minute long.
final class AccountServer: Sendable {
    struct Record {
        var time = 0.0
        var isFinished = false
        /// Taken off Continue Listening.
        var isHidden = false
        /// When it last changed: by the server's clock, or, from a session recorded on a device,
        /// by the device's.
        var lastUpdate = 0.0
    }

    private let records = OSAllocatedUnfairLock(initialState: [String: Record]())
    /// The server's clock, in milliseconds. It moves on by one with each change, so it is behind
    /// the devices' clocks.
    private let clock = OSAllocatedUnfairLock(initialState: Date().timeIntervalSince1970 * 1000)
    /// While set, requests whose path ends in it get no answer. "" is all of them.
    let silence = OSAllocatedUnfairLock<String?>(initialState: nil)
    /// Since it was restarted, it knows none of the sessions it opened before.
    let isRestarted = OSAllocatedUnfairLock(initialState: false)
    private let page = try! Fixture.data("items-page")

    subscript(_ item: LibraryItem) -> Record? { records.withLock { $0[item.id] } }

    func change(_ id: String, at date: Double? = nil, _ change: @Sendable (inout Record) -> Void) {
        let now = clock.withLock { $0 += 1; return $0 }
        records.withLock { records in
            change(&records[id, default: Record()])
            records[id]?.lastUpdate = date ?? now
        }
    }

    private func json(_ id: String, _ record: Record) -> [String: Any] {
        [
            "id": "progress-\(id)", "libraryItemId": id, "episodeId": NSNull(), "duration": 60, "progress": record.time / 60,
            "currentTime": record.time, "isFinished": record.isFinished, "lastUpdate": record.lastUpdate, "hideFromContinueListening": record.isHidden,
        ]
    }

    /// `date` comes with a session recorded on a device; what changed later than that stays.
    private func reach(_ time: Double, in id: String, at date: Double? = nil) {
        let record = self.records.withLock { $0[id] }
        guard record?.time != time, date.map({ $0 >= record?.lastUpdate ?? 0 }) ?? true else { return }
        change(id, at: date) { $0.time = time; $0.isFinished = 60 - time < 10; $0.isHidden = false }
    }

    func stub() -> StubServer {
        StubServer { [self] request in
            while let end = silence.withLock({ $0 }), request.url?.path().hasSuffix(end) == true { try await Task.sleep(for: .milliseconds(10)) }
            let path = request.url?.pathComponents ?? [], body = request.jsonBody
            let all = records.withLock { $0 }
            switch (request.httpMethod, path.dropFirst(2).first, path.last) {
            case (_, "me", "me"):
                return (200, StubServer.json(["mediaProgress": all.map { json($0.key, $0.value) }]))
            case (_, "me", "items-in-progress"):
                let items = try JSONSerialization.jsonObject(with: page) as? [String: Any]
                let started = (items?["results"] as? [[String: Any]])?.filter { all[$0["id"] as? String ?? ""].map { !$0.isFinished && $0.time > 0 } == true }
                return (200, StubServer.json(["libraryItems": started ?? []]))
            case (_, "me", "remove-from-continue-listening"):
                change(String(path[4].dropFirst("progress-".count))) { $0.isHidden = true }
                return (200, Data())
            case ("PATCH", "me", let id?):
                let isFinished = body?["isFinished"] as? Bool, isHidden = body?["hideFromContinueListening"] as? Bool
                change(id) {
                    if isFinished == false, $0.isFinished { $0.time = 0 }
                    $0.isFinished = isFinished ?? $0.isFinished
                    $0.isHidden = isHidden ?? $0.isHidden
                }
                return (200, Data())
            case ("GET", "me", let id?):
                return records.withLock { $0[id] }.map { (200, StubServer.json(json(id, $0))) } ?? (404, Data())
            case (_, "items", "play"):
                let record = all[path[3]] ?? Record()
                return (200, StubServer.json([
                    "id": path[3], "libraryItemId": path[3], "displayTitle": "A book", "duration": 60, "currentTime": record.isFinished ? 0 : record.time,
                    "chapters": [], "audioTracks": [["index": 1, "startOffset": 0, "duration": 60]], "playMethod": 0,
                ] as [String: Any]))
            case (_, "session", let last):
                let isLocal = last == "local"
                guard isLocal || !isRestarted.withLock({ $0 }) else { return (404, Data()) }
                let id = isLocal ? body?["libraryItemId"] as? String : path[3]
                if let id, let time = body?["currentTime"] as? Double { reach(time, in: id, at: body?["updatedAt"] as? Double) }
                return (200, Data())
            default:
                return (200, Data())
            }
        }
    }
}

/// One account on two devices: what the Mac, with a book paused in its player, makes of what the
/// iPhone does with that book.
@MainActor
@Suite(.takingTurns) struct TwoDevicesTests {
    let books = try! Fixture.decode(ItemsPage.self, "items-page").results
    let server = AccountServer()
    let root = FileManager.default.temporaryDirectory.appending(path: "cabs-devices-\(UUID().uuidString)")

    var book: LibraryItem { books[0] }
    var key: ProgressKey { ProgressKey(itemID: book.id) }

    /// A player with the first two books downloaded and queued.
    private func device(_ name: String, _ stub: StubServer) throws -> Player {
        let root = root.appending(path: name), books = Array(books.prefix(2))
        try DownloadManager.storeSilence(for: books, in: root)
        let client = APIClient(credentials: stub.credentials(), store: InMemoryCredentialStore(), transport: stub.transport)
        let player = Player.forTests(client, downloads: DownloadManager.forTests(client, root: root))
        for book in books { player.queue.add(book, at: .last) }
        return player
    }

    private func session() -> Session {
        let stub = server.stub()
        return Session(client: APIClient(credentials: stub.credentials(), store: InMemoryCredentialStore(), transport: stub.transport), storage: .temporary)
    }

    /// The Mac has heard the start of the book, and paused.
    private func pausedMac() async throws -> (player: Player, stub: StubServer) {
        let stub = server.stub(), mac = try device("Mac", stub)
        await mac.play(book)
        try await mac.listen()
        mac.pause()
        try await untilTold(stub, by: "/sync")
        return (mac, stub)
    }

    /// A paused device tells the server, and then asks for the date that this has given the progress.
    private func untilTold(_ stub: StubServer, by request: String) async throws {
        try await until {
            let paths = stub.requests.compactMap { $0.url?.path() }
            guard let told = paths.lastIndex(where: { $0.hasSuffix(request) }) else { return false }
            return paths[told...].contains("/api/me/progress/\(book.id)")
        }
        try await moment()
    }

    /// The Mac plays the book without the server, which took too long to answer and now does.
    private func macPlayingAlone(from place: Double, _ stub: StubServer? = nil) async throws -> Player {
        let mac = try device("Mac", stub ?? server.stub())
        mac.serverPatience = .milliseconds(100)
        mac.outbox.note(key, currentTime: place)
        server.silence.withLock { $0 = "" }
        await mac.play(book)
        #expect(mac.isPlaying)
        #expect((place...place + 1).contains(mac.currentTime))
        server.silence.withLock { $0 = nil }
        return mac
    }

    /// The iPhone goes on from there to 0:40.
    private func iPhoneListensOn() async throws {
        let phone = try device("iPhone", server.stub())
        await phone.play(book)
        await phone.seek(to: 40)
        try await phone.listen()
        await phone.stop()
        #expect((40...42).contains(server[book]?.time ?? 0))
    }

    private func moment() async throws { try await Task.sleep(for: .milliseconds(300)) }

    private func until(_ isTrue: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<200 where !isTrue() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(isTrue(), sourceLocation: sourceLocation)
    }

    /// The places `stub`'s device told the server.
    private func told(_ stub: StubServer) -> [Double] {
        stub.requests.filter { $0.url?.path().hasPrefix("/api/session/") == true }.compactMap { $0.jsonBody?["currentTime"] as? Double }
    }

    @Test(arguments: [false, true]) func closingWhatIsPausedLeavesANewerPlaceAlone(byPlayingAnother: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, _) = try await pausedMac()
        try await iPhoneListensOn()
        let place = server[book]?.time

        if byPlayingAnother { await mac.play(books[1]) }
        await mac.stop()

        #expect(server[book]?.time == place)
    }

    @Test func playPicksUpANewerPlace() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, stub) = try await pausedMac()
        try await iPhoneListensOn()
        let before = told(stub).count

        mac.resume()
        #expect(mac.isPlaying, "doesn't wait for the server")
        try await until { mac.currentTime >= 40 }
        try await mac.listen()
        mac.pause()
        await mac.stop()

        #expect(told(stub).count > before)
        #expect(told(stub).dropFirst(before).allSatisfy { $0 >= 40 }, "never sends the old place: \(told(stub))")
    }

    /// Play, and Pause before the server has answered: only once it is known whether the place is
    /// an old one is anything sent.
    @Test func nothingIsSentBeforeTheServerHasAnswered() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, stub) = try await pausedMac()
        try await iPhoneListensOn()
        let before = told(stub).count

        server.silence.withLock { $0 = "" }
        mac.resume()
        try await mac.listen()
        mac.pause()
        try await moment()
        #expect(told(stub).count == before)
        server.silence.withLock { $0 = nil }
        try await until { mac.currentTime >= 40 }
        try await until { told(stub).count > before }

        #expect(told(stub).last ?? 0 >= 40)
        #expect(!mac.isPlaying)
        await mac.stop()
    }

    /// A book started on the iPhone arrives with its place, in case there is no server when it is
    /// first played.
    @Test func anArrivalBringsItsPlace() async throws {
        server.change(book.id) { $0.time = 25 }
        let mac = session()

        await mac.syncQueue()

        #expect(mac.queue.contains(key))
        #expect(mac.outbox.startPosition(for: key) == 25)
        await mac.end()
    }

    /// Time left and "Played", on every screen, are what the last refresh said.
    @Test func aRefreshTellsWhereEverythingStands() async throws {
        server.change(book.id) { $0.time = 25 }
        let mac = session()
        await mac.refresh()

        server.change(book.id) { $0.time = 40 }
        await mac.refresh()
        #expect(mac.outbox.startPosition(for: key) == 40)
        #expect(mac.outbox.finished.isEmpty)

        server.change(book.id) { $0.isFinished = true }
        await mac.refresh()
        #expect(mac.outbox.startPosition(for: key) == nil)
        #expect(mac.outbox.finished == [key])
        await mac.end()
    }

    /// What is done here shows without asking the server again.
    @Test func whatIsDoneHereShowsAtOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = try device("Mac", server.stub())
        let other = ProgressKey(itemID: books[1].id), again = MediaEntry(item: books[2], episode: nil)

        await mac.markPlayed(again.id).value
        #expect(mac.outbox.finished == [again.id])
        await mac.enqueue(again, at: .last).value
        #expect(mac.outbox.finished.isEmpty)
        #expect(again.remaining(from: mac.outbox.startPosition(for: again.id)) == again.duration, "starts over")
        mac.queue.remove(again.id)

        await mac.play(book)
        await mac.seek(to: 20)
        await mac.play(books[1])
        #expect((20...22).contains(mac.outbox.startPosition(for: key) ?? 0), "where it was left for the other")

        await mac.seek(to: 59.5)
        try await until { mac.currentKey == key && mac.isPlaying }
        #expect(mac.outbox.finished == [other], "heard to the end")
        #expect(mac.downloads.state(of: other) == .none)
        await mac.seek(to: 59.5)
        try await until { mac.queue.entries.isEmpty }
        #expect(mac.currentKey == key, "stays in the player: nothing comes after it")
        #expect(mac.outbox.finished == [other, key])
        await mac.stop()
    }

    /// Started without the server, the book is where the server says once it answers: the iPhone
    /// had reached 0:40, or had finished it.
    @Test(arguments: [false, true]) func aLateAnswerCounts(isFinished: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        server.change(book.id) { $0.time = 40; $0.isFinished = isFinished }
        let mac = try await macPlayingAlone(from: 5)

        if isFinished {
            try await until { mac.currentKey?.itemID == books[1].id && mac.isPlaying }
            #expect(!mac.queue.contains(key))
        } else {
            try await until { mac.currentTime >= 40 }
        }
        await mac.stop()
        #expect(mac.outbox.pending[key]?.currentTime ?? 40 >= 40, "the old place is never sent")
        #expect(mac.outbox.pending[key] == nil || !isFinished)
    }

    /// A book finished long ago is heard again. That a slow server still calls it finished when
    /// it answers doesn't end that.
    @Test func aLateAnswerLeavesWhatIsHeardAgain() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        server.change(book.id) { $0.time = 60; $0.isFinished = true }
        let mac = try await macPlayingAlone(from: 0)
        await mac.catchUp()?.value

        #expect(mac.isPlaying)
        #expect((0...2).contains(mac.currentTime))
        #expect(mac.queue.contains(key))
        await mac.stop()
    }

    /// Moving on the device says where to go on, whatever the server would have answered.
    @Test func aMoveWhilePausedIsSentAtOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, _) = try await pausedMac()
        try await iPhoneListensOn()

        await mac.seek(to: 20)
        try await until { server[book]?.time == 20 }
        mac.resume()
        try await moment()

        #expect((20...22).contains(mac.currentTime))
        await mac.stop()
        #expect((20...22).contains(server[book]?.time ?? 0))
    }

    /// So does moving while the server is still being asked.
    @Test(arguments: [false, true]) func aMoveBeforeTheAnswerCounts(isDragged: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, _) = try await pausedMac()
        try await iPhoneListensOn()

        server.silence.withLock { $0 = "" }
        mac.resume()
        if isDragged { await mac.scrub(to: 20) } else { await mac.seek(to: 20) }
        server.silence.withLock { $0 = nil }
        try await moment()

        #expect((20...22).contains(mac.currentTime))
        await mac.stop()
        #expect((20...22).contains(server[book]?.time ?? 0))
    }

    @Test func aRefreshMovesWhatIsPaused() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let stub = server.stub()
        server.change(book.id) { $0.time = 5 }
        let mac = Session(client: APIClient(credentials: stub.credentials(), store: InMemoryCredentialStore(), transport: stub.transport), storage: .temporary)
        await mac.syncQueue()
        await mac.player.play(book, paused: true)
        #expect(mac.player.currentTime == 5)
        try await iPhoneListensOn()

        await mac.syncQueue()

        #expect(mac.player.currentTime == server[book]?.time)
        #expect(told(stub).isEmpty)
        await mac.end()
    }

    /// Finished on the iPhone, with Mark as Played at the very place where the Mac is, or heard to
    /// its end: it leaves the Mac's player and Queue, and stays finished.
    @Test(arguments: [false, true], [false, true]) func whatWasFinishedElsewhereLeaves(isHeardToTheEnd: Bool, isPlayPressed: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, _) = try await pausedMac()
        server.change(key.itemID) { $0.isFinished = true; if isHeardToTheEnd { $0.time = 60 } }

        if isPlayPressed {
            mac.resume()
            try await until { mac.currentKey?.itemID == books[1].id && mac.isPlaying }
        } else {
            await mac.catchUp()?.value
            #expect(mac.loaded == nil)
        }

        #expect(mac.queue.entries.map(\.id.itemID) == [books[1].id])
        #expect(mac.downloads.state(of: key) == .none)
        await mac.stop()
        #expect(server[book]?.isFinished == true)
    }

    /// Taken off the Queue on the iPhone, a started book leaves the Mac's too, and its player.
    /// Queued again on the Mac, it is back on both, at its place.
    @Test(arguments: [false, true]) func whatWasRemovedElsewhereLeaves(isLoaded: Bool) async throws {
        server.change(book.id) { $0.time = 5 }
        let mac = session(), phone = session()
        await mac.syncQueue()
        await phone.syncQueue()
        if isLoaded { await mac.player.play(book, paused: true) }

        await phone.player.removeFromQueue(key).value
        await mac.syncQueue()
        #expect(mac.queue.entries.isEmpty)
        #expect(mac.player.loaded == nil)

        await mac.player.enqueue(MediaEntry(item: book, episode: nil), at: .last).value
        await mac.syncQueue()
        await phone.syncQueue()
        #expect(mac.queue.contains(key))
        #expect(phone.queue.contains(key))
        #expect(server[book]?.time == 5)
        await mac.end()
        await phone.end()
    }

    /// So does a book that was played here without a session.
    @Test func whatWasPlayedWithoutASessionLeavesToo() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let stub = server.stub(), mac = try await macPlayingAlone(from: 5, stub)
        await mac.catchUp()?.value
        try await mac.listen()
        mac.pause()
        try await untilTold(stub, by: "/local")
        server.change(book.id) { $0.isHidden = true }

        await mac.catchUp()?.value

        #expect(mac.loaded == nil)
        #expect(!mac.queue.contains(key))
    }

    /// Play on a book that was removed elsewhere means it is wanted again.
    @Test func playingKeepsWhatWasRemovedElsewhere() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        server.change(book.id) { $0.time = 5 }
        let (mac, _) = try await pausedMac()
        server.change(book.id) { $0.isHidden = true }
        let place = mac.currentTime

        mac.resume()
        await mac.catchUp()?.value
        #expect(mac.isPlaying)
        #expect(mac.currentKey == key)
        try await until { mac.currentTime > place }
        mac.pause()

        try await until { server[book]?.isHidden == false }
        #expect(mac.queue.contains(key))
        await mac.stop()
    }

    /// Played on the Mac since it was removed, but the server hasn't heard of it: the book is
    /// still being opened, or was heard without a connection.
    @Test(arguments: [false, true]) func aSyncKeepsWhatWasPlayedSince(isOffline: Bool) async throws {
        server.change(book.id) { $0.time = 5; $0.isHidden = true }
        let mac = session()
        if isOffline {
            mac.queue.add(book, at: .last)
            mac.outbox.record(key, title: book.title, startTime: 5, currentTime: 9, duration: 60, listened: 4)
        } else {
            server.silence.withLock { $0 = "/play" }
            Task { await mac.player.play(book, paused: true) }
            try await until { mac.player.loadingKey == key }
        }

        await mac.syncQueue()

        #expect(mac.queue.contains(key))
        server.silence.withLock { $0 = nil }
        await mac.end()
    }

    /// The server takes a pause close to the end for the end. That is no reason to take the book
    /// away from the one who paused it. `isAlone`: it was started without the server.
    @Test(arguments: [false, true]) func aPauseCloseToTheEndKeepsTheBook(isAlone: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        server.change(book.id) { $0.time = 5 }
        let mac = try await isAlone ? macPlayingAlone(from: 5) : pausedMac().player
        await mac.catchUp()?.value
        mac.pause()
        await mac.seek(to: 52)

        await mac.catchUp()?.value
        #expect(server[book]?.isFinished == true)
        #expect(mac.currentKey == key)
        mac.resume()
        try await moment()

        #expect(mac.isPlaying)
        #expect((52...54).contains(mac.currentTime))
        #expect(mac.queue.contains(key))
        await mac.stop()
    }

    /// The Mac has heard the book to its end, with nothing after it in the Queue.
    private func finishedMac() async throws -> (player: Player, stub: StubServer) {
        let stub = server.stub(), mac = try device("Mac", stub)
        mac.queue.remove(ProgressKey(itemID: books[1].id))
        await mac.play(book)
        await mac.seek(to: 59.5)
        try await until { mac.queue.entries.isEmpty }
        try await untilTold(stub, by: "/sync")
        #expect(server[book]?.isFinished == true)
        #expect(mac.currentKey == key, "stays in the player")
        return (mac, stub)
    }

    /// Play then starts it over, back in the Queue, also from its page and without a connection.
    @Test(arguments: [false, true], [false, true]) func playAfterTheEndStartsOver(isOffline: Bool, isFromItsPage: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, _) = try await finishedMac()
        if isOffline { server.silence.withLock { $0 = "" } }

        if isFromItsPage { Task { await mac.play(book) } } else { mac.togglePlayPause() }
        try await until { mac.isPlaying }
        try await mac.listen()

        #expect(mac.currentTime < 3)
        #expect(mac.errorMessage == nil)
        #expect(mac.queue.entries.map(\.id) == [key])
        #expect(!mac.outbox.finished.contains(key))
        mac.pause()
        server.silence.withLock { $0 = nil }
        try await until { server[book]?.isFinished == false }
        #expect((server[book]?.time ?? 60) < 3)
        await mac.stop()
        #expect(mac.downloads.state(of: key) == .done, "it is in the Queue")
    }

    /// Moving back after the end works too, and Play goes on from there.
    @Test func movingBackAfterTheEndGoesOnFromThere() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, _) = try await finishedMac()

        await mac.skip(by: -30)
        try await until { server[book]?.isFinished == false }
        #expect(mac.currentTime == 30)
        mac.resume()
        try await mac.listen()

        #expect((30...33).contains(mac.currentTime))
        #expect(mac.errorMessage == nil)
        #expect(mac.queue.entries.map(\.id) == [key])
        await mac.stop()
    }

    /// What was finished stays on the device only as long as it is in the player.
    @Test(arguments: [false, true]) func whatWasFinishedLeavesTheDeviceWithThePlayer(byPlayingAnother: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, _) = try await finishedMac()
        #expect(mac.downloads.state(of: key) == .done)

        if byPlayingAnother { await mac.play(books[1]) } else { await mac.stop() }

        #expect(mac.downloads.state(of: key) == .none)
        #expect(server[book]?.isFinished == true)
        await mac.stop()
    }

    /// What comes next is the Queue without what the player shows, and only without that: what is
    /// loaded, though it may have ended, or else the first entry.
    @Test func upNextLeavesOutOnlyWhatIsShown() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, _) = try await finishedMac()
        mac.queue.add(books[1], at: .last)
        #expect(mac.upNext.map(\.id.itemID) == [books[1].id])

        await mac.play(books[1])
        mac.queue.add(books[2], at: .last)
        #expect(mac.upNext.map(\.id.itemID) == [books[2].id])

        await mac.stop()
        #expect(mac.upNext.map(\.id.itemID) == [books[2].id])
    }

    /// Finished on the Mac, then started over on the iPhone: the Mac goes on where the iPhone is,
    /// with Play or when it comes to the front.
    @Test(arguments: [false, true]) func whatWasStartedOverElsewhereGoesOnFromThere(isPlayPressed: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, stub) = try await finishedMac()
        let before = told(stub).count
        try await iPhoneListensOn()

        if isPlayPressed { mac.resume() } else { await mac.catchUp()?.value }
        try await until { mac.currentTime >= 40 && mac.currentTime < 50 }
        #expect(mac.isPlaying == isPlayPressed)
        await mac.stop()

        #expect(told(stub).dropFirst(before).allSatisfy { $0 >= 40 }, "never sends an old place: \(told(stub))")
        #expect((40...45).contains(server[book]?.time ?? 0))
    }

    /// That it was heard to the end elsewhere too is no reason not to start it over here.
    @Test func whatWasFinishedTwiceStartsOver() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (mac, _) = try await finishedMac()
        server.change(book.id) { $0.time = 60; $0.isFinished = true }

        await mac.catchUp()?.value
        #expect(mac.currentKey == key)
        mac.resume()
        await mac.catchUp()?.value
        try await mac.listen()

        #expect(mac.isPlaying)
        #expect(mac.currentTime < 3)
        #expect(mac.queue.entries.map(\.id) == [key])
        await mac.stop()
    }

    /// Listening without a session reaches the server while it goes on: started before the server
    /// answered (`isAlone`), or after a restart, which ends its sessions.
    @Test(arguments: [false, true]) func theServerHearsWhatIsPlayedWithoutASession(isAlone: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        server.change(book.id) { $0.time = 5 }
        let stub = server.stub()
        let mac = try await isAlone ? macPlayingAlone(from: 5, stub) : device("Mac", stub)
        mac.syncInterval = 0.5
        server.isRestarted.withLock { $0 = true }
        await mac.play(book)

        try await until { (server[book]?.time ?? 0) > 6 }
        #expect(mac.isPlaying)
        await mac.seek(to: 30)
        try await until { (server[book]?.time ?? 0) > 30 }
        await mac.seek(to: 40)
        mac.pause()
        try await until { (server[book]?.time ?? 0) >= 40 && mac.outbox.pending.isEmpty }

        let sent = stub.requests(to: "/api/session/local").compactMap(\.jsonBody)
        #expect(Set(sent.compactMap { $0["id"] as? String }).count == 1, "one session in the server's history")
        let listened = sent.compactMap { $0["timeListening"] as? Double }
        #expect(listened.count > 2 && listened == listened.sorted(), "it has all that was listened to: \(listened)")
        await mac.stop()
    }

    /// Stopping (removing it, quitting) tells the server where, with or without a session.
    @Test(arguments: [false, true]) func theServerHearsWhereItStopsWithoutASession(isAlone: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        server.change(book.id) { $0.time = 5 }
        let mac = try await isAlone ? macPlayingAlone(from: 5) : device("Mac", server.stub())
        await mac.play(book)
        await mac.catchUp()?.value
        server.isRestarted.withLock { $0 = true }
        await mac.seek(to: 30)
        try await moment()

        await mac.stop()

        #expect((30...32).contains(server[book]?.time ?? 0))
        #expect(mac.outbox.pending.isEmpty)
    }

    /// Played again later, it is another session in the server's history.
    @Test func eachListenIsASession() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let stub = server.stub(), mac = try await macPlayingAlone(from: 5, stub)
        for _ in 0..<2 {
            await mac.catchUp()?.value
            try await mac.listen()
            await mac.stop()
            server.silence.withLock { $0 = "/play" }
            await mac.play(book)
            server.silence.withLock { $0 = nil }
        }
        await mac.catchUp()?.value
        await mac.stop()

        let sent = stub.requests(to: "/api/session/local").compactMap { $0.jsonBody?["id"] as? String }
        #expect(Set(sent).count == sent.count && sent.count >= 2)
    }

    /// Syncs don't pile up while the server doesn't answer: once it does, it hears the latest.
    /// Until then, what is played without a session is kept as it goes on.
    @Test(arguments: [false, true]) func aSilentServerHearsTheLatest(isAlone: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let stub = server.stub(), mac = try await isAlone ? macPlayingAlone(from: 5, stub) : device("Mac", stub)
        mac.syncInterval = 0.1
        await mac.play(book)
        await mac.catchUp()?.value
        let syncs = { stub.requests.count { $0.url?.path().hasPrefix("/api/session/") == true } }
        server.silence.withLock { $0 = "" }
        try await moment()
        let before = syncs(), place = mac.currentTime
        try await Task.sleep(for: .seconds(2))
        #expect(syncs() - before <= 1, "one at a time")
        if isAlone { #expect((mac.outbox.pending[key]?.currentTime ?? 0) > place + 1) }

        await mac.seek(to: 30)
        server.silence.withLock { $0 = nil }

        try await until { (server[book]?.time ?? 0) > 30 }
        #expect(syncs() - before <= 5, "sent \(syncs() - before) syncs")
        await mac.stop()
    }

    /// What a session recorded here gives the progress is this device's date. The server's clock
    /// is behind, so what is listened to elsewhere afterwards has an earlier one.
    @Test func whatIsHeardElsewhereCountsWhenThisClockIsAhead() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = try await macPlayingAlone(from: 5)
        await mac.catchUp()?.value
        try await mac.listen()
        mac.pause()
        try await until { mac.outbox.pending.isEmpty && (server[book]?.time ?? 0) >= 5 }
        await mac.catchUp()?.value
        try await iPhoneListensOn()

        await mac.catchUp()?.value

        #expect((40...42).contains(mac.currentTime))
        await mac.stop()
    }
}

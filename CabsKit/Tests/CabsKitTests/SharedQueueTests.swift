import Foundation
import os
import Testing
@testable import CabsKit

/// One account, one Queue: what was changed in it on one device is the same on the others once they
/// have synced. The account has four books and two episodes, in two libraries.
@MainActor
@Suite struct SharedQueueTests {
    typealias Loses = @Sendable (URLRequest) async -> AccountServer.Loss?

    let server = AccountServer()
    private static let names = ["Pride", "Study", "Moby", "Frankenstein", "Bridges", "Mall"]
    private static let entries = Dictionary(uniqueKeysWithValues: zip(names, Fixture.entries))

    /// A device that syncs when it is told to, and not because of a change.
    private func device(_ server: AccountServer? = nil, loses: @escaping Loses = { _ in nil }) -> Session {
        let session = session((server ?? self.server).stub(loses: loses))
        session.pause = .zero
        session.queue.onChange = nil
        return session
    }

    private func session(_ stub: StubServer) -> Session {
        Session(client: APIClient(credentials: stub.credentials(), store: InMemoryCredentialStore(), transport: stub.transport), storage: .temporary)
    }

    private func key(_ name: String) -> ProgressKey { Self.entries[name]!.id }
    private func names(_ keys: [ProgressKey]) -> String { keys.map { key in Self.names.first { self.key($0) == key }! }.joined(separator: " ") }
    private func queue(_ session: Session) -> String { names(session.queue.entries.map(\.id)) }

    private func add(_ names: String, to session: Session, at position: QueueStore.Position = .last) async {
        for name in names.split(separator: " ") { await session.player.enqueue(Self.entries[String(name)]!, at: position).value }
    }

    /// The Queue as a device gets it that asks now.
    private func onTheServer(_ server: AccountServer? = nil) async throws -> (queue: String, addsUp: Bool, playlists: Int) {
        let read = try await ServerQueue(from: device(server).client, known: [:])
        return (names(read.keys(last: [])), read.addsUp, read.libraries.map(\.playlists.count).reduce(0, +))
    }

    private func until(_ isTrue: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<200 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(isTrue(), sourceLocation: sourceLocation)
    }

    // MARK: Changes

    /// Books and episodes mixed, started or not.
    @Test func whatIsChangedOnOneDeviceIsTheSameOnTheOther() async throws {
        let phone = device(), mac = device()
        await add("Bridges Mall Pride", to: phone)
        await phone.sendQueue()
        await mac.syncQueue()
        #expect(queue(mac) == "Bridges Mall Pride")
        #expect(Set(server.playlists.withLock { $0 }.map(\.description)) == ["Places in the Cabs Queue: 1, 2", "Places in the Cabs Queue: 3"])

        server.change(key("Mall")) { $0.time = 5 }
        await add("Moby", to: mac, at: .next)
        mac.queue.move(fromOffsets: [3], toOffset: 1) // Pride below Moby
        await mac.player.removeFromQueue(key("Mall")).value
        await add("Study", to: mac)
        await mac.sendQueue()
        await phone.syncQueue()

        #expect(queue(phone) == "Moby Pride Bridges Study")
        #expect(queue(mac) == queue(phone))
        let there = try await onTheServer()
        #expect(there.queue == queue(phone) && there.addsUp && there.playlists == 2)
    }

    /// Finished on one device, it leaves the other. The last entry takes its library's playlist with it.
    @Test func whatIsPlayedLeavesTheOther() async throws {
        let phone = device(), mac = device()
        await add("Pride Bridges", to: phone)
        await phone.sendQueue()
        await mac.syncQueue()

        await phone.player.markPlayed(key("Pride")).value
        await phone.sendQueue()
        await mac.syncQueue()

        #expect(queue(mac) == "Bridges")
        #expect(server.playlists.withLock { $0 }.map(\.description) == ["Places in the Cabs Queue: 1"])
    }

    @Test func aDeviceWithNothingNewWritesNothing() async throws {
        let stub = server.stub(), phone = device(), mac = session(stub)
        await add("Pride Bridges Study", to: phone)
        await phone.sendQueue()
        await mac.syncQueue()
        await mac.syncQueue()
        #expect(queue(mac) == "Pride Bridges Study")
        #expect(stub.requests.allSatisfy { $0.httpMethod == "GET" || $0.url?.path() == "/api/authorize" })

        // Nor does it ask, if only told to send what is new.
        let asked = stub.requests(to: "/api/libraries").count
        await mac.sendQueue()
        #expect(stub.requests(to: "/api/libraries").count == asked)
    }

    /// Each had a Queue of its own before they synced for the first time.
    @Test func theFirstSyncKeepsWhatEachDeviceHas() async throws {
        let phone = device(), mac = device()
        await add("Bridges Pride", to: phone)
        await add("Moby Pride Mall", to: mac)

        await phone.syncQueue()
        await mac.syncQueue()
        await phone.syncQueue()

        #expect(queue(phone) == "Bridges Pride Moby Mall")
        #expect(queue(mac) == queue(phone))
    }

    /// At the same moment, so that both make the playlists.
    @Test func twoFirstSyncsAtOnceEndInOnePlaylistEach() async throws {
        for _ in 0..<20 {
            let server = AccountServer(), phone = device(server), mac = device(server)
            await add("Bridges Pride", to: phone)
            await add("Moby Mall", to: mac)

            async let first = phone.syncQueue()
            async let second = mac.syncQueue()
            _ = await (first, second)
            #expect([phone, mac].contains { $0.queue.entries.count == 4 }, "whoever was last has found the other's")
            for device in [phone, mac, phone] { await device.syncQueue() }

            #expect(Set(queue(phone).split(separator: " ")) == ["Bridges", "Pride", "Moby", "Mall"])
            #expect(queue(mac) == queue(phone))
            let there = try await onTheServer(server)
            #expect(there.queue == queue(phone) && there.addsUp && there.playlists == 2)
        }
    }

    /// The Mac made its own at the same moment, and lost its connection while putting the two together.
    @Test func aSecondPlaylistDoesNotStay() async throws {
        let isCutOff = Flag(), phone = device(), mac = device { isCutOff.isSet && $0.httpMethod == "DELETE" ? .request : nil }
        await add("Bridges Pride", to: phone)
        await phone.sendQueue()
        let moby = key("Moby"), pride = key("Pride")
        server.playlists.withLock { playlists in
            let first = playlists.first { $0.keys == [pride] }!
            playlists.append(.init(id: "second", library: first.library, createdAt: first.createdAt + 1, name: first.name, description: first.description, keys: [moby]))
        }

        isCutOff.set()
        await mac.syncQueue()
        #expect(queue(mac) == "Bridges Pride Moby")
        isCutOff.clear()
        await mac.syncQueue()
        await phone.syncQueue()

        #expect(queue(phone) == queue(mac))
        let there = try await onTheServer()
        #expect(there.queue == "Bridges Pride Moby" && there.addsUp && there.playlists == 2)
    }

    // MARK: What is in progress

    /// Started elsewhere, it joins at the top, the latest first, below what is loaded in the player.
    @Test(arguments: [false, true]) func whatIsInProgressJoinsAtTheTop(isLoaded: Bool) async throws {
        let mac = device()
        await add("Pride Study", to: mac)
        await mac.sendQueue()
        if isLoaded { await mac.player.play(Self.entries["Pride"]!.item, paused: true) }

        server.change(key("Mall")) { $0.time = 5 }
        server.change(key("Moby")) { $0.time = 5 }
        await mac.syncQueue()

        #expect(queue(mac) == (isLoaded ? "Pride Moby Mall Study" : "Moby Mall Pride Study"))
        #expect(try await onTheServer().queue == queue(mac))
        await mac.end()
    }

    /// Put first on the iPhone, it is what the paused Mac goes on with.
    @Test func whatIsPausedMakesWayForWhatIsFirstElsewhere() async throws {
        let phone = device(), mac = device()
        await add("Pride Study", to: phone)
        await phone.sendQueue()
        await mac.syncQueue()
        await mac.player.play(Self.entries["Pride"]!.item, paused: true)

        phone.queue.move(fromOffsets: [1], toOffset: 0)
        await phone.sendQueue()
        await mac.syncQueue()

        try await until { mac.player.currentKey == key("Study") && !mac.player.isLoading }
        #expect(queue(mac) == "Study Pride" && !mac.player.isPlaying)
        await mac.end()
    }

    /// Taken off without a connection, what is in progress stays off, on the other device too.
    @Test func whatWasTakenOffWithoutAConnectionStaysOff() async throws {
        server.change(key("Pride")) { $0.time = 5 }
        let isOffline = Flag(), phone = device { _ in isOffline.isSet ? .request : nil }, mac = device()
        await add("Bridges", to: phone)
        await phone.sendQueue()
        await mac.syncQueue()
        #expect(queue(mac) == "Pride Bridges")

        isOffline.set()
        await phone.player.removeFromQueue(key("Pride")).value
        await phone.syncQueue()
        #expect(queue(phone) == "Bridges" && server[key("Pride")]?.isHidden == false)

        isOffline.clear()
        await phone.syncQueue()
        await mac.syncQueue()
        #expect(queue(phone) == "Bridges" && queue(mac) == "Bridges")
        #expect(server[key("Pride")]?.isHidden == true)
        #expect(server[key("Pride")]?.time == 5)
    }

    // MARK: Changed outside Cabs

    @Test func changesInTheWebAppCount() async throws {
        let phone = device(), mac = device(), study = key("Study"), mall = key("Mall")
        await add("Bridges Pride Mall Moby", to: phone)
        await phone.sendQueue()
        await mac.syncQueue()

        // Another book is put in there, and an episode is taken out.
        server.playlists.withLock { playlists in
            for index in playlists.indices {
                if playlists[index].keys.contains(mall) { playlists[index].keys.removeAll { $0 == mall } } else { playlists[index].keys.append(study) }
            }
        }
        await phone.syncQueue()
        await mac.syncQueue()
        #expect(queue(phone) == "Bridges Pride Moby Study")
        #expect(queue(mac) == queue(phone))
        #expect(try await onTheServer().addsUp)

        // Deleting the playlist empties that part of the Queue, except for what is in progress.
        server.change(key("Moby")) { $0.time = 5 }
        server.playlists.withLock { $0.removeAll { $0.keys.contains(study) } }
        await phone.syncQueue()
        await mac.syncQueue()
        #expect(queue(phone) == "Moby Bridges")
        #expect(queue(mac) == queue(phone))
    }

    /// Removed from the server, it leaves every Queue, and doesn't keep what else is new from getting there.
    @Test func whatIsGoneFromTheServerHoldsNothingUp() async throws {
        let phone = device(), mac = device()
        await add("Pride Bridges", to: phone)
        await phone.sendQueue()
        await mac.syncQueue()

        await add("Moby Mall Study", to: phone)
        server.lose(key("Moby"))
        server.lose(key("Bridges"))
        await phone.syncQueue()
        await mac.syncQueue()

        #expect(queue(phone) == "Pride Mall Study")
        #expect(queue(mac) == queue(phone))
        #expect(try await onTheServer().addsUp)
    }

    // MARK: Without a connection

    @Test func changesMadeWithoutAConnectionAreAllThereAfterwards() async throws {
        let isOffline = Flag(), loses: Loses = { _ in isOffline.isSet ? .request : nil }
        let phone = device(loses: loses), mac = device(loses: loses)
        await add("Bridges Pride Mall Study", to: phone)
        await phone.sendQueue()
        await mac.syncQueue()

        isOffline.set()
        await add("Moby", to: phone, at: .next)
        await phone.player.removeFromQueue(key("Pride")).value
        mac.queue.move(fromOffsets: [3], toOffset: 0) // Study to the top
        await add("Frankenstein", to: mac)
        await phone.syncQueue()
        await mac.syncQueue()
        #expect(queue(phone) == "Moby Bridges Mall Study")
        #expect(queue(mac) == "Study Bridges Pride Mall Frankenstein")

        isOffline.clear()
        for device in [phone, mac, phone] { await device.syncQueue() }
        #expect(queue(phone) == "Study Moby Bridges Mall Frankenstein")
        #expect(queue(mac) == queue(phone))
    }

    /// Whichever request of a sync is the one that gets lost, or its answer: neither device loses
    /// anything by that, not even until the next sync. Frankenstein was played before.
    @Test(arguments: [AccountServer.Loss.request, .answer]) func aLostConnectionLosesNothing(_ loss: AccountServer.Loss) async throws {
        var number = 0, wasLost = true
        while wasLost {
            number += 1
            let server = AccountServer(), countdown = Countdown(), isOffline = Flag()
            server.change(key("Frankenstein")) { $0.time = 60; $0.isFinished = true }
            let phone = device(server) { _ in isOffline.isSet ? .request : countdown.isOver() ? loss : nil }, mac = device(server)
            await add("Bridges Pride Mall Study", to: phone)
            await phone.sendQueue()
            await mac.syncQueue()

            isOffline.set()
            await add("Frankenstein", to: phone, at: .next)
            isOffline.clear()
            phone.queue.move(fromOffsets: [4], toOffset: 1) // Study below it
            phone.queue.remove(key("Mall"))
            let wanted = queue(phone)
            #expect(wanted == "Frankenstein Study Bridges Pride")
            countdown.start(at: number)
            await phone.syncQueue()
            wasLost = countdown.wasOver

            #expect(queue(phone) == wanted, "request \(number)")
            await mac.syncQueue()
            #expect(["Bridges", "Pride", "Study"].allSatisfy { mac.queue.contains(key($0)) }, "request \(number): \(queue(mac))")
            await phone.syncQueue()
            await mac.syncQueue()
            #expect(queue(phone) == wanted && queue(mac) == wanted, "request \(number): \(queue(phone)), \(queue(mac))")
        }
        #expect(number > 8, "every request of a sync was lost once")
    }

    /// Neither what a device got from the server nor what it lost to it is a change made on this
    /// device, though it couldn't write its own then: what is done to those entries later on counts.
    @Test func whatCameFromTheServerIsNoChangeOfThisDevice() async throws {
        let isCutOff = Flag(), phone = device { isCutOff.isSet && $0.httpMethod != "GET" ? .request : nil }, mac = device()
        await add("Bridges Pride", to: phone)
        await phone.sendQueue()
        await mac.syncQueue()

        await mac.player.removeFromQueue(key("Pride")).value
        await add("Moby", to: mac)
        await mac.sendQueue()
        await add("Study", to: phone)
        isCutOff.set()
        await phone.syncQueue()
        #expect(queue(phone) == "Bridges Study Moby")

        await mac.player.removeFromQueue(key("Moby")).value
        await add("Pride", to: mac)
        await mac.sendQueue()
        isCutOff.clear()
        await phone.syncQueue()
        await mac.syncQueue()

        #expect(queue(phone) == "Bridges Study Pride")
        #expect(queue(mac) == queue(phone))
    }

    /// The server answers, but not for the playlists: the Queue stays as it is, and the Inbox still
    /// looks for what is new.
    @Test func theInboxDoesWithoutTheQueue() async throws {
        server.change(key("Pride")) { $0.time = 60; $0.isFinished = true }
        let account = server.stub()
        let stub = StubServer { request in
            if request.url?.path().contains("playlists") == true { return (500, Data()) }
            let (data, response) = try await account.transport(request)
            return ((response as! HTTPURLResponse).statusCode, data)
        }
        let mac = session(stub)
        mac.queue.add(Self.entries["Moby"]!.item, at: .last)

        await mac.refresh()

        #expect(queue(mac) == "Moby")
        #expect(mac.outbox.finished == [key("Pride")])
        #expect(stub.requests.contains { $0.url?.path().hasSuffix("/items") == true })
    }

    // MARK: When

    /// Every answer about a playlist holds all of it.
    @Test func changesMadeInARowGoOutTogether() async throws {
        let stub = server.stub(), phone = session(stub)
        phone.pause = .milliseconds(200)
        await add("Pride Bridges", to: phone)
        try await until { !phone.queue.hasNews }
        let syncs = stub.requests(to: "/api/me").count

        await add("Study Moby Mall", to: phone)
        phone.queue.move(fromOffsets: [4], toOffset: 0)
        phone.queue.remove(key("Study"))
        #expect(stub.requests(to: "/api/me").count == syncs, "not yet")
        try await until { !phone.queue.hasNews }

        #expect(stub.requests(to: "/api/me").count == syncs + 1)
        #expect(try await onTheServer().queue == "Mall Pride Bridges Moby")
    }

    /// Whichever request of a sync is on its way when something is changed here: it goes out too, in
    /// that sync or in one more, by itself.
    @Test func aChangeDuringASyncIsSentToo() async throws {
        var number = 0, wasMade = true
        while wasMade {
            number += 1
            let server = AccountServer(), countdown = Countdown(), study = Self.entries["Study"]!.item
            let changed = OSAllocatedUnfairLock<Session?>(initialState: nil)
            let phone = session(server.stub { _ in
                if countdown.isOver() { await changed.withLock { $0 }?.queue.add(study, at: .next) }
                return nil
            })
            phone.pause = .zero
            changed.withLock { $0 = phone }
            await add("Bridges Pride", to: phone)
            try await until { !phone.queue.hasNews }

            countdown.start(at: number)
            phone.queue.add(Self.entries["Mall"]!.item, episode: Self.entries["Mall"]!.episode, at: .next)
            try await until { !phone.queue.hasNews }
            wasMade = countdown.wasOver

            let wanted = wasMade ? "Study Mall Bridges Pride" : "Mall Bridges Pride", there = try await onTheServer(server)
            #expect(queue(phone) == wanted && there.queue == wanted && there.addsUp, "request \(number): \(queue(phone)), \(there)")
            changed.withLock { $0 = nil }
        }
        #expect(number > 7, "there was a change at every request of a sync")
    }

    /// Whichever request of a sync is on its way when another device writes its own changes: they
    /// all count. One of them is something that was played, and the server hears just then that it
    /// is queued again.
    @Test func whatAnotherDeviceWritesDuringASyncStays() async throws {
        var number = 0, wasWritten = true
        while wasWritten {
            number += 1
            let server = AccountServer(), countdown = Countdown(), isOffline = Flag()
            server.change(key("Frankenstein")) { $0.time = 60; $0.isFinished = true }
            let mac = device(server) { _ in isOffline.isSet ? .request : nil }
            let phone = device(server) { _ in
                if countdown.isOver() { isOffline.clear(); await mac.sendQueue() }
                return nil
            }
            await add("Bridges Pride Mall Study", to: phone)
            await phone.sendQueue()
            await mac.syncQueue()

            isOffline.set()
            await add("Frankenstein", to: mac)
            mac.queue.remove(key("Pride"))
            await add("Moby", to: phone, at: .next)
            phone.queue.remove(key("Mall"))
            countdown.start(at: number)
            await phone.syncQueue()
            wasWritten = countdown.wasOver
            isOffline.clear()
            for device in [mac, phone, mac] { await device.syncQueue() }

            let there = try await onTheServer(server)
            #expect(there.queue.split(separator: " ").sorted() == ["Bridges", "Frankenstein", "Moby", "Study"] && there.addsUp, "request \(number): \(there)")
            #expect(there.queue.hasPrefix("Moby"), "request \(number): \(there); the others' order can differ if both set it at the same moment")
            #expect(queue(phone) == there.queue && queue(mac) == there.queue, "request \(number): \(queue(phone)), \(queue(mac))")
        }
        #expect(number > 8, "the other device wrote at every request of a sync")
    }

    /// While another device is writing, the places in the playlists don't add up. A moment later its
    /// Queue is there.
    @Test func aDeviceWaitsForAnotherThatIsWriting() async throws {
        let isHalfway = Flag(), hasRead = Flag(), countdown = Countdown()
        let mac = device {
            guard $0.httpMethod == "PATCH", $0.url?.path().contains("playlists") == true, countdown.isOver() else { return nil }
            isHalfway.set()
            while !hasRead.isSet { try? await Task.sleep(for: .milliseconds(1)) }
            return nil
        }
        let phone = device {
            if $0.url?.path() == "/api/me", isHalfway.isSet { hasRead.set() } // the last thing it reads
            return nil
        }
        phone.pause = .milliseconds(300)
        await add("Bridges Pride Mall Study", to: phone)
        await phone.sendQueue()
        await mac.syncQueue()

        mac.queue.move(fromOffsets: [2], toOffset: 0) // Mall to the top
        countdown.start(at: 2) // It has told the places of the books, and not yet those of the episodes.
        async let written: Void = mac.sendQueue()
        try await until { isHalfway.isSet }
        await phone.syncQueue()
        await written

        #expect(queue(mac) == "Mall Bridges Pride Study")
        #expect(queue(phone) == queue(mac))
        let there = try await onTheServer()
        #expect(there.queue == queue(mac) && there.addsUp)
    }

    /// Quitting the Mac app and signing out don't wait for a pause in the changes.
    @Test(arguments: [false, true]) func whatWasJustChangedIsSentBeforeTheAppGoesAway(bySigningOut: Bool) async throws {
        let stub = server.stub(), app = AppModel(store: InMemoryCredentialStore(), storage: .temporary, transport: stub.transport)
        try app.didSignIn(stub.credentials())
        guard case .signedIn(let session) = app.phase else { Issue.record("not signed in"); return }
        session.queue.add(Self.entries["Pride"]!.item, at: .last)

        if bySigningOut { await app.signOut() } else { await app.stopPlayback() }

        #expect(try await onTheServer().queue == "Pride")
    }

    // MARK: At random

    /// One person uses their devices in turn, and each time finds the Queue exactly as they left it.
    @Test(arguments: 0..<20) func theQueueIsWhereItWasLeft(_ run: Int) async throws {
        let server = AccountServer(), devices = [device(server), device(server), device(server)]
        var left = ""
        for step in 0..<12 {
            let device = devices.randomElement()!
            await device.syncQueue()
            #expect(queue(device) == left, "step \(step)")
            for _ in 0..<Int.random(in: 1...3) { await changeSomething(on: device) }
            left = queue(device)
            await device.sendQueue()
            #expect(queue(device) == left, "step \(step)")
            let there = try await onTheServer(server)
            #expect(there.queue == left && there.addsUp, "step \(step): \(there) instead of \(left)")
        }
    }

    /// Two or three devices are changed at once, while the connection comes and goes: in the end all
    /// have the same Queue, with everything that was only ever put in it.
    @Test(arguments: 0..<20) func everythingAtOnceEndsInOneQueue(_ run: Int) async throws {
        let server = AccountServer(), isBad = Flag(), rate = [0, 0.05, 0.2][run % 3]
        isBad.set()
        let loses: Loses = { _ in isBad.isSet && .random(in: 0..<1) < rate ? [.request, .answer].randomElement()! : nil }
        let devices = (0...(1 + run % 2)).map { _ in
            let device = session(server.stub(loses: loses))
            device.pause = .milliseconds(run % 4)
            return device
        }
        var putIn: Set<ProgressKey> = [], takenOut: Set<ProgressKey> = []
        for _ in 0..<60 {
            let device = devices.randomElement()!, before = Set(device.queue.entries.map(\.id))
            await changeSomething(on: device)
            let after = Set(device.queue.entries.map(\.id))
            putIn.formUnion(after.subtracting(before))
            takenOut.formUnion(before.subtracting(after))
            try await Task.sleep(for: .milliseconds(.random(in: 0...5)))
        }
        isBad.clear()
        for device in devices + devices + devices { await device.syncQueue() }

        let there = try await onTheServer(server)
        #expect(there.addsUp && there.playlists <= 2)
        for device in devices {
            #expect(queue(device) == there.queue)
            #expect(!device.queue.hasNews)
        }
        #expect(putIn.subtracting(takenOut).isSubset(of: devices[0].queue.entries.map(\.id)))
    }

    private func changeSomething(on device: Session) async {
        let queued = device.queue.entries.indices
        switch Int.random(in: 0..<10) {
        case 0..<5:
            await add(Self.names.randomElement()!, to: device, at: Bool.random() ? .next : .last)
        case 5..<7 where !queued.isEmpty:
            device.queue.move(fromOffsets: [queued.randomElement()!], toOffset: .random(in: 0...queued.count))
        case 7 where !queued.isEmpty:
            await device.player.markPlayed(device.queue.entries.randomElement()!.id).value
        case 8... where !queued.isEmpty:
            await device.player.removeFromQueue(device.queue.entries.randomElement()!.id).value
        default:
            break
        }
    }
}

/// Counts a device's requests, to have something happen at a certain one.
private final class Countdown: Sendable {
    private let left = OSAllocatedUnfairLock(initialState: 0)

    func start(at number: Int) { left.withLock { $0 = number } }
    /// Counts one more; whether this is the one.
    func isOver() -> Bool { left.withLock { $0 -= 1; return $0 == 0 } }
    var wasOver: Bool { left.withLock { $0 <= 0 } }
}

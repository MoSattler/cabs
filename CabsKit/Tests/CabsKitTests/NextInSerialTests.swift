import Foundation
import Testing
@testable import CabsKit

/// A serial goes on in the Queue: finishing one of its episodes there queues the one after it.
@MainActor
@Suite struct NextInSerialTests {
    static let showID = try! Fixture.decode(LibraryItem.self, "podcast-expanded").id
    let book = try! Fixture.decode(ItemsPage.self, "items-page").results[0]

    private func key(_ number: Int) -> ProgressKey {
        ProgressKey(itemID: Self.showID, episodeID: "ep-\(number)")
    }

    /// Milliseconds since 1970: episode 87 and on, a week apart.
    private static func published(_ number: Int) -> Double {
        1_794_268_800_000 + Double(number - 87) * 604_800_000
    }

    /// Signal and Noise as `type` ("serial" or "episodic"), with a feed, and of its episodes 87,
    /// 88 and 89 those in `held` on the server.
    private static func podcast(type: String, held: [Int]) throws -> Data {
        var podcast = try JSONSerialization.jsonObject(with: Fixture.data("podcast-expanded")) as! [String: Any]
        var media = podcast["media"] as! [String: Any]
        var metadata = media["metadata"] as! [String: Any]
        metadata["type"] = type
        metadata["feedUrl"] = "https://example.com/feed.xml"
        media["metadata"] = metadata
        let template = (media["episodes"] as! [[String: Any]])[0]
        media["episodes"] = held.map { number in
            var episode = template
            episode["id"] = "ep-\(number)"
            episode["title"] = "Ep. \(number)"
            episode["guid"] = "feed-\(number)"
            episode["enclosure"] = ["url": "https://example.com/\(number).mp3"]
            episode["publishedAt"] = published(number)
            return episode
        }
        podcast["media"] = media
        return StubServer.json(podcast)
    }

    /// The podcast as `podcast` makes it, with `finished` heard to the end, for an admin unless
    /// not `admin`. Its feed has all three episodes, and the server reads it for admins only, and
    /// only if `feedAnswers`. Asked to download one, the server has 88 from then on.
    private func server(type: String = "serial", held: [Int] = [87, 88, 89], finished: [Int] = [], admin: Bool = true, feedAnswers: Bool = true, arrived: Flag = Flag()) throws -> StubServer {
        let podcast = try Self.podcast(type: type, held: held)
        let fetched = try Self.podcast(type: type, held: Set(held + [88]).sorted())
        let progress = StubServer.json(["mediaProgress": finished.map {
            ["id": "progress-\($0)", "libraryItemId": Self.showID, "episodeId": "ep-\($0)", "duration": 600, "progress": 1, "currentTime": 600, "isFinished": true]
        }])
        let feed = StubServer.json(["podcast": ["metadata": [String: Any](), "episodes": [89, 88, 87].map {
            ["title": "Ep. \($0)", "guid": "feed-\($0)", "publishedAt": Self.published($0), "enclosure": ["url": "https://example.com/\($0).mp3"]]
        }]])
        let libraryID = try Fixture.decode(LibraryItem.self, "podcast-expanded").libraryId, showID = Self.showID
        return StubServer { request in
            switch (request.httpMethod ?? "GET", request.url!.path()) {
            case ("GET", "/api/items/\(showID)"): return (200, arrived.isSet ? fetched : podcast)
            case ("GET", "/api/me"): return (200, progress)
            case ("POST", "/api/authorize"):
                return (200, StubServer.json(["user": ["type": admin ? "root" : "user", "permissions": ["update": admin, "delete": admin]]]))
            case ("POST", "/api/podcasts/feed"): return admin && feedAnswers ? (200, feed) : (admin ? 502 : 403, Data())
            case ("POST", "/api/podcasts/\(showID)/download-episodes"):
                arrived.set()
                return (200, Data())
            case ("GET", "/api/libraries/\(libraryID)/episode-downloads"): return (200, StubServer.json(["queue": []]))
            case ("GET", let path) where path.hasPrefix("/api/podcasts/\(showID)/episode/"): return (200, Data())
            default: return (404, Data()) // an episode's progress: never listened to
            }
        }
    }

    private func session(_ server: StubServer) -> Session {
        let session = Session(client: APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport), storage: .temporary)
        session.fetcher.pause = .milliseconds(20)
        return session
    }

    @Test func queuesTheEpisodeAfterTheFinishedOneLast() async throws {
        let session = session(try server())
        session.queue.add(book, at: .last)

        await session.nextInSerial.queue(after: key(87))
        #expect(session.queue.entries.map(\.title) == [book.title, "Ep. 88"])
    }

    @Test func onlyInASerial() async throws {
        let server = try server(type: "episodic")
        let session = session(server)

        await session.nextInSerial.queue(after: key(87))
        #expect(session.queue.entries.isEmpty)
        #expect(server.requests(to: "/api/podcasts/feed").isEmpty && server.requests(to: "/api/me").isEmpty)
    }

    /// The very next episode or none: 88 was heard already, so 89 doesn't take its place.
    @Test func onlyTheVeryNextOneAndOnlyIfUnfinished() async throws {
        let session = session(try server(finished: [88]))

        await session.nextInSerial.queue(after: key(87))
        #expect(session.queue.entries.isEmpty)
    }

    @Test func aQueuedNextEpisodeStaysWhereItIs() async throws {
        let session = session(try server())
        let show = try JSONDecoder().decode(LibraryItem.self, from: Self.podcast(type: "serial", held: [87, 88, 89]))
        session.queue.add(show, episode: show.media.episodes?[1], at: .last)
        session.queue.add(book, at: .last)

        await session.nextInSerial.queue(after: key(87))
        #expect(session.queue.entries.map(\.title) == ["Ep. 88", book.title])
    }

    @Test func theNewestEpisodeHasNoneAfterIt() async throws {
        let session = session(try server())

        await session.nextInSerial.queue(after: key(89))
        #expect(session.queue.entries.isEmpty)
    }

    /// The server has 87 and 89. After 87 comes 88, so far only in the feed: the server fetches
    /// it, and then it is queued.
    @Test func fetchesTheNextEpisodeFromTheFeed() async throws {
        let arrived = Flag()
        let server = try server(held: [87, 89], arrived: arrived)
        let session = session(server)

        await session.nextInSerial.queue(after: key(87))
        let asked = try #require(server.requests(to: "/api/podcasts/\(Self.showID)/download-episodes").first?.httpBody)
        let sent = try #require(try JSONSerialization.jsonObject(with: asked) as? [[String: Any]])
        #expect(sent.map { $0["guid"] as? String } == ["feed-88"])
        #expect(session.queue.entries.map(\.title) == ["Ep. 88"])
    }

    /// An admin's page lists the feed too. While it can't be read, what comes after 87 isn't
    /// known, so 89, the next the server has, doesn't take 88's place.
    @Test func withoutItsFeedAnAdminsNextIsUnknown() async throws {
        let session = session(try server(held: [87, 89], feedAnswers: false))
        await session.abilities.refresh(client: session.client)

        await session.nextInSerial.queue(after: key(87))
        #expect(session.queue.entries.isEmpty)
    }

    /// Anyone else's page lists only the server's episodes: after 87 comes 89.
    @Test func forAnyoneElseOnlyTheServersEpisodesCount() async throws {
        let session = session(try server(held: [87, 89], admin: false))
        await session.abilities.refresh(client: session.client)

        await session.nextInSerial.queue(after: key(87))
        #expect(session.queue.entries.map(\.title) == ["Ep. 89"])
    }

    /// Marked as played on the Queue's screen, an episode is finished in the Queue; marked
    /// anywhere else, it isn't.
    @Test func markingAsPlayedFinishesInTheQueueOnlyThere() async throws {
        let session = session(try server())
        var finished: [ProgressKey] = []
        session.player.onFinish = { finished.append($0) }

        session.player.markPlayed(key(87))
        session.player.markPlayed(key(88), inQueue: true)
        #expect(finished == [key(88)])
    }

    @Test func theSessionQueuesWhatFollowsWhatWasFinishedInTheQueue() async throws {
        let session = session(try server())

        session.player.markPlayed(key(87), inQueue: true)
        for _ in 0..<100 where session.queue.entries.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.queue.entries.map(\.title) == ["Ep. 88"])
    }
}

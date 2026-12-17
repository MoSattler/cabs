import Foundation
import Testing
@testable import CabsKit

/// A podcast's page lists its whole feed; what the server doesn't have is fetched on request.
@MainActor
@Suite struct FeedEpisodeTests {
    /// Signal and Noise with two episodes on the server, put there as files (no feed ids).
    let show = try! Fixture.decode(LibraryItem.self, "podcast-expanded")

    private func feedEpisode(_ title: String, guid: String? = nil, url: String? = nil, at position: Int = 0) -> FeedEpisode {
        var fields: [String: JSONValue] = ["title": .string(title)]
        if let guid { fields["guid"] = .string(guid) }
        if let url { fields["enclosure"] = .object(["url": .string(url)]) }
        return FeedEpisode(.object(fields), position: position)!
    }

    private func held(_ title: String, guid: String? = nil, url: String? = nil) throws -> Episode {
        var json: [String: Any] = ["id": UUID().uuidString, "libraryItemId": show.id, "title": title]
        if let guid { json["guid"] = guid }
        if let url { json["enclosure"] = ["url": url] }
        return try JSONDecoder().decode(Episode.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func tellsWhatTheServerDoesNotHave() throws {
        let onServer = [
            try held("By its id", guid: "g1", url: "https://example.com/other.mp3"),
            try held("By its address", url: "https://example.com/2.mp3?tracking=old"),
            try held("Put there by hand"),
            try held("Same title, another episode", guid: "g9"),
        ]
        let feed = [
            feedEpisode("Renamed since", guid: "g1", url: "https://example.com/1.mp3"),
            feedEpisode("By its address, renamed", url: "https://example.com/2.mp3?tracking=new"),
            feedEpisode("put there by HAND", guid: "g3", url: "https://example.com/3.mp3"),
            feedEpisode("Same title, another episode", guid: "g4", url: "https://example.com/4.mp3"),
            feedEpisode("New", guid: "g5", url: "https://example.com/5.mp3"),
        ]
        #expect(FeedEpisode.missing(feed, from: onServer).map(\.title) == ["Same title, another episode", "New"])
        #expect(feed[0].match(in: onServer)?.title == "By its id")
        #expect(feed[4].match(in: onServer) == nil)
        #expect(feed[4].key == "g5" && feedEpisode("No id", url: "https://example.com/6.mp3?x=1").key == "https://example.com/6.mp3")
    }

    /// The stub's server: until `arrived` is set it is downloading the episode with feed id
    /// `fetching`; once it is set the download is over and episode 88 is there. `stale` lists
    /// nothing all along, as the server does when it answers from its cache.
    private func server(arrived: Flag, failing: Flag = Flag(), fetching: String = "feed-88", stale: Bool = false) -> StubServer {
        let item = show
        return StubServer { request in
            switch (request.httpMethod ?? "GET", request.url!.path()) {
            case ("POST", "/api/podcasts/\(item.id)/download-episodes"):
                return failing.isSet ? (403, Data()) : (200, Data())
            case ("GET", "/api/libraries/\(item.libraryId)/episode-downloads"):
                let busy: [String: Any] = arrived.isSet || stale
                    ? ["queue": []]
                    : ["currentDownload": ["libraryItemId": item.id, "guid": fetching], "queue": []]
                return (200, StubServer.json(busy))
            case ("GET", "/api/items/\(item.id)"):
                // Episode 88 is the one being fetched: on the server only once it has arrived.
                var podcast = try JSONSerialization.jsonObject(with: Fixture.data("podcast-expanded")) as! [String: Any]
                var media = podcast["media"] as! [String: Any]
                let episodes = media["episodes"] as! [[String: Any]]
                media["episodes"] = arrived.isSet ? episodes : episodes.filter { ($0["title"] as? String)?.contains("88") == false }
                podcast["media"] = media
                return (200, StubServer.json(podcast))
            case ("GET", _):
                return (404, Data()) // its progress: never listened to
            default:
                return (200, Data())
            }
        }
    }

    private func fetcher(_ server: StubServer) -> (EpisodeFetcher, Player) {
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let player = Player.forTests(client)
        let fetcher = EpisodeFetcher(client: client, player: player)
        fetcher.pause = .milliseconds(20)
        return (fetcher, player)
    }

    @Test func fetchesToTheServerThenQueues() async throws {
        let arrived = Flag()
        let server = server(arrived: arrived)
        let (fetcher, player) = fetcher(server)
        // In the feed, and after the download on the server under the same title.
        let wanted = feedEpisode("Ep. 88: The Sound of a Dead Mall", guid: "feed-88", url: "https://example.com/88.mp3")

        let fetching = Task { await fetcher.fetch(wanted, of: show, then: .queue(.last)) }
        for _ in 0..<100 where fetcher.state(of: wanted, in: show.id) != .fetching { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fetcher.state(of: wanted, in: show.id) == .fetching)
        #expect(player.queue.entries.isEmpty, "not before the server has it")

        arrived.set()
        await fetching.value
        #expect(fetcher.state(of: wanted, in: show.id) == nil)
        #expect(fetcher.arrivals == 1)
        #expect(player.queue.entries.map(\.title) == ["Ep. 88: The Sound of a Dead Mall"])

        let asked = try #require(server.requests(to: "/api/podcasts/\(show.id)/download-episodes").first?.httpBody)
        let sent = try #require(try JSONSerialization.jsonObject(with: asked) as? [[String: Any]])
        #expect(sent.first?["guid"] as? String == "feed-88", "the episode goes to the server as the feed has it")
    }

    @Test func waitsForTheEpisodeWhenTheServersListLeavesItOut() async throws {
        // The server's list predates the request and says nothing is downloading.
        let arrived = Flag()
        let server = server(arrived: arrived, stale: true)
        let (fetcher, player) = fetcher(server)
        let wanted = feedEpisode("Ep. 88: The Sound of a Dead Mall", guid: "feed-88", url: "https://example.com/88.mp3")

        let fetching = Task { await fetcher.fetch(wanted, of: show, then: .queue(.last)) }
        let downloads = "/api/libraries/\(show.libraryId)/episode-downloads"
        for _ in 0..<100 where server.requests(to: downloads).count < 4 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(server.requests(to: downloads).count >= 4)
        #expect(fetcher.state(of: wanted, in: show.id) == .fetching, "an empty list is no sign the server is done")

        arrived.set()
        await fetching.value
        #expect(fetcher.state(of: wanted, in: show.id) == nil)
        #expect(player.queue.entries.map(\.title) == ["Ep. 88: The Sound of a Dead Mall"])
    }

    @Test func followsWhatTheServerFetchesByItself() async throws {
        // Just subscribed: the server is fetching the newest episode, unasked.
        let arrived = Flag()
        let (fetcher, _) = fetcher(server(arrived: arrived))
        var told = 0
        fetcher.onArrival = { told += 1 }

        fetcher.follow(show)
        fetcher.follow(show) // one watcher per podcast
        for _ in 0..<100 where fetcher.incoming[show.id] == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fetcher.incoming[show.id]?.count == 1)
        #expect(told == 0)

        // No page is waiting for it: the session is told, and looks for what is new.
        arrived.set()
        for _ in 0..<100 where told == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(told == 1)
        #expect(fetcher.arrivals == 1)
        #expect(fetcher.incoming[show.id] == nil)
    }

    /// The show with a feed, and with the server set to download five new episodes per look.
    private func showWithFeed() throws -> LibraryItem {
        var podcast = try JSONSerialization.jsonObject(with: Fixture.data("podcast-expanded")) as! [String: Any]
        var media = podcast["media"] as! [String: Any]
        var metadata = media["metadata"] as! [String: Any]
        metadata["feedUrl"] = "https://example.com/feed.xml"
        media["metadata"] = metadata
        media["maxNewEpisodesToDownload"] = 5
        podcast["media"] = media
        return try JSONDecoder().decode(LibraryItem.self, from: JSONSerialization.data(withJSONObject: podcast))
    }

    /// A stub server whose feed gains episode 89 once `published` is set. Until `downloaded` is
    /// set, the server is downloading it. A `reader` is refused the look and the feed.
    private func feedServer(for podcast: LibraryItem, published: Flag, downloaded: Flag, reader: Bool = false) -> StubServer {
        StubServer { request in
            switch (request.httpMethod ?? "GET", request.url!.path()) {
            case ("GET", "/api/podcasts/\(podcast.id)/checknew"):
                return reader ? (403, Data()) : (200, StubServer.json(["episodes": [["title": "Ep. 89"]]]))
            case ("POST", "/api/podcasts/feed"):
                guard !reader else { return (403, Data()) }
                var episodes: [[String: Any]] = [["title": "Ep. 88", "guid": "feed-88", "enclosure": ["url": "https://example.com/88.mp3"]]]
                if published.isSet {
                    episodes.insert(["title": "Ep. 89", "guid": "feed-89", "enclosure": ["url": "https://example.com/89.mp3"]], at: 0)
                }
                return (200, StubServer.json(["podcast": ["metadata": [String: Any](), "episodes": episodes]]))
            case ("GET", "/api/libraries/\(podcast.libraryId)/episode-downloads"):
                let busy: [String: Any] = downloaded.isSet
                    ? ["queue": []]
                    : ["currentDownload": ["libraryItemId": podcast.id, "guid": "feed-89"], "queue": []]
                return (200, StubServer.json(busy))
            default:
                return (404, Data())
            }
        }
    }

    /// Pulling a podcast's page down has the server look for new episodes now and follows what
    /// it downloads, then reads the feed again: opening the page again doesn't.
    @Test func pullingHasTheServerLookAndReadsTheFeedAgain() async throws {
        let podcast = try showWithFeed()
        let published = Flag(), downloaded = Flag()
        let server = feedServer(for: podcast, published: published, downloaded: downloaded)
        let (fetcher, _) = fetcher(server)
        let feeds = PodcastFeeds(client: APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport))
        let checknew = "/api/podcasts/\(podcast.id)/checknew"

        await feeds.load(for: podcast)
        published.set()
        await feeds.load(for: podcast)
        #expect(server.requests(to: "/api/podcasts/feed").count == 1)
        #expect(feeds.episodes[podcast.id]?.map(\.title) == ["Ep. 88"], "opened again, the page has the feed it read first")

        await PodcastDetailView.lookForNew(in: podcast, feeds: feeds, fetcher: fetcher)
        #expect(server.requests(to: checknew).map { $0.url?.query() } == ["limit=5"], "as many as the server's own look downloads")
        #expect(server.requests(to: "/api/podcasts/feed").count == 2)
        #expect(feeds.episodes[podcast.id]?.map(\.title) == ["Ep. 89", "Ep. 88"])
        for _ in 0..<100 where fetcher.incoming[podcast.id] == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fetcher.incoming[podcast.id] == ["feed-89"], "what the server downloads is followed")

        downloaded.set()
        for _ in 0..<100 where fetcher.incoming[podcast.id] != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fetcher.arrivals == 1)
    }

    /// The server refuses the look to anyone but its admins: then the feed isn't asked for.
    @Test func pullingAsAReaderAsksForNoFeed() async throws {
        let podcast = try showWithFeed()
        let server = feedServer(for: podcast, published: Flag(), downloaded: Flag(), reader: true)
        let (fetcher, _) = fetcher(server)
        let feeds = PodcastFeeds(client: APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport))

        await PodcastDetailView.lookForNew(in: podcast, feeds: feeds, fetcher: fetcher)
        #expect(server.requests(to: "/api/podcasts/\(podcast.id)/checknew").count == 1)
        #expect(server.requests(to: "/api/podcasts/feed").isEmpty)
        #expect(server.requests(to: "/api/libraries/\(podcast.libraryId)/episode-downloads").isEmpty)
        #expect(feeds.episodes.isEmpty && fetcher.incoming.isEmpty)
    }

    @Test func leavesOutAWebsitesPageBuilderCodes() {
        let notes = #"The story so far. [us_btn text="RSS Feed" link="url:https%3A%2F%2Fexample.com%2Ffeed|||" style="4"][us_separator size="small"][us_single_image image="5324" size="full" align="center"] Thanks for listening [Music]."#
        #expect(notes.withoutShortcodes == "The story so far.  Thanks for listening [Music].")
        #expect("[vc_row][vc_column_text]Kept[/vc_column_text][/vc_row] [1] [applause]".withoutShortcodes == "Kept [1] [applause]")
        #expect(feedEpisode("Coded").descriptionPlain == nil)
        let coded = FeedEpisode(.object(["title": .string("Coded"), "descriptionPlain": .string(#"[us_btn text="RSS Feed"]"#)]), position: 0)
        #expect(coded?.descriptionPlain == nil, "nothing left of it")
        #expect(HTMLText.plain(#"<p>Notes</p>[us_separator size=&quot;small&quot;]<p>More</p>"#).contains("us_separator") == false)
    }

    @Test func saysWhenTheServerCouldNotGetIt() async throws {
        // The server lists the download, then is done without the episode among its episodes.
        let arrived = Flag()
        let (fetcher, player) = fetcher(server(arrived: arrived, fetching: "feed-x"))
        let lost = feedEpisode("Never arrives", guid: "feed-x", url: "https://example.com/x.mp3")
        let fetching = Task { await fetcher.fetch(lost, of: show, then: .queue(.next)) }
        for _ in 0..<100 where fetcher.incoming[show.id] == nil { try await Task.sleep(for: .milliseconds(10)) }
        arrived.set()
        await fetching.value
        #expect(fetcher.state(of: lost, in: show.id) == .failed("Your server couldn't download this episode."))
        #expect(player.queue.entries.isEmpty)

        // The list never shows it, and it doesn't come.
        let (waiting, _) = self.fetcher(server(arrived: Flag(), stale: true))
        waiting.patience = .milliseconds(100)
        await waiting.fetch(lost, of: show, then: .queue(.next))
        #expect(waiting.state(of: lost, in: show.id) == .failed("Your server hasn't fetched this episode yet."))

        // The server refuses to download at all (not an admin).
        let failing = Flag()
        failing.set()
        let (refused, _) = self.fetcher(server(arrived: arrived, failing: failing))
        await refused.fetch(lost, of: show, then: .play)
        #expect(refused.state(of: lost, in: show.id) == .failed("The server returned an error (403)."))
    }
}

import Foundation
import OSLog
import Testing
@testable import CabsKit

/// What the server answers in the podcast search tests: an admin's view, nothing subscribed
/// yet, and a feed with two episodes, at any address but a missing or an untitled one.
enum PodcastStub {
    static let search = StubServer.json([
        [
            "id": 703_889_772, "artistId": 712_379_884, "title": "Revolutions", "artistName": "Mike Duncan",
            "releaseDate": "2025-06-30T01:34:00Z",
            "genres": ["Podcasts", "History"], "cover": "https://example.com/cover.jpg", "trackCount": 400,
            "feedUrl": "https://example.com/revolutions.xml", "pageUrl": "https://example.com/page", "explicit": false,
        ],
        ["id": 2, "title": "No Feed"],
    ])
    static let libraries = StubServer.json(["libraries": [
        ["id": "lib1", "name": "Audiobooks", "mediaType": "book", "folders": [["id": "f1", "fullPath": "/audiobooks"]]],
        ["id": "lib2", "name": "Podcasts", "mediaType": "podcast", "folders": [["id": "f2", "fullPath": "/podcasts"]]],
    ]])
    /// The server says where it read the feed.
    static func feed(at address: String?) -> Data { StubServer.json(["podcast": [
        "metadata": [
            "title": address?.contains("untitled") == true ? "" : "Revolutions", "author": "Mike Duncan",
            "image": "https://cdn.example.com/art.jpg", "categories": ["History"], "feedUrl": address ?? "", "explicit": "yes",
            "language": "en", "type": "serial", "link": "https://example.com", "description": "<p>A history of revolutions.</p>", "descriptionPlain": "A history of revolutions.",
        ],
        "episodes": [
            ["title": "Older", "publishedAt": 1_000_000, "duration": "12:34", "season": "1", "episode": "1", "descriptionPlain": " The first one. ", "subtitle": "", "enclosure": ["url": "https://example.com/1.mp3"]],
            ["title": "Newest", "publishedAt": 2_000_000, "durationSeconds": 90, "duration": "", "season": "", "episode": "", "enclosure": ["url": "https://example.com/2.mp3"]],
            ["title": "", "publishedAt": 3_000_000],
        ],
    ]]) }

    static func server(type: String = "admin", create: Int = 200, feedDown: Flag = Flag()) -> StubServer {
        StubServer { request in
            switch (request.httpMethod ?? "GET", request.url?.path() ?? "") {
            case ("POST", "/api/authorize"): (200, StubServer.json(["user": ["id": "u1", "username": "reader", "type": type, "permissions": ["update": true, "delete": true]]]))
            case ("GET", "/api/libraries"): (200, libraries)
            case ("GET", "/api/libraries/lib2/items"): (200, StubServer.json(["results": [], "total": 0]))
            case ("GET", "/api/search/podcast"): (200, search)
            case ("POST", "/api/podcasts/feed"):
                if feedDown.isSet {
                    (502, Data())
                } else if let address = request.jsonBody?["rssFeed"] as? String, address.contains("missing") {
                    (404, Data("Podcast RSS feed request failed or invalid response data".utf8))
                } else {
                    (200, feed(at: request.jsonBody?["rssFeed"] as? String))
                }
            case ("POST", "/api/podcasts"): (create, create == 200 ? try Fixture.data("podcast-expanded") : Data((create == 400 ? "Invalid podcast path" : "Podcast already exists").utf8))
            case ("POST", _): (200, Data())
            default: (404, Data())
            }
        }
    }
}

@MainActor
@Suite struct PodcastSearchTests {
    static func model(_ server: StubServer) -> PodcastSearchModel {
        PodcastSearchModel(client: APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport), country: "de")
    }

    @Test func asksTheServerForPodcasts() async throws {
        let server = PodcastStub.server()
        let model = Self.model(server)
        await model.search("a")
        #expect(model.results.isEmpty && server.requests.isEmpty, "one letter doesn't search")

        await model.search(" revolutions ")
        #expect(model.results.map(\.title) == ["Revolutions", "No Feed"])
        #expect(model.results.first?.details == "History · 400 episodes")
        #expect(model.searchedFor == "revolutions")
        let query = try #require(server.requests(to: "/api/search/podcast").first?.url?.query())
        #expect(query.contains("term=revolutions") && query.contains("country=de"))
    }

    /// Adding sends what the server's own web app sends, has the server follow the feed, and
    /// asks for the newest episode.
    @Test func addsAPodcastToTheServer() async throws {
        let server = PodcastStub.server()
        let model = Self.model(server)
        await model.load()
        await model.search("revolutions")
        let podcast = try #require(model.results.first)
        #expect(model.canAdd == true && !model.isInLibrary(podcast))

        await model.add(podcast)
        #expect(model.adding[podcast.id] == nil)
        #expect(model.isInLibrary(podcast))
        // From then on it is the server's podcast: its page is the library's.
        #expect(model.libraryItem(for: podcast)?.id == "e96e0db1-9833-4341-82ae-44240c43c30f")

        #expect(server.requests(to: "/api/podcasts/feed").first?.jsonBody?["rssFeed"] as? String == "https://example.com/revolutions.xml")
        let created = try #require(server.requests(to: "/api/podcasts").first?.jsonBody)
        #expect(created["path"] as? String == "/podcasts/Revolutions")
        #expect(created["folderId"] as? String == "f2" && created["libraryId"] as? String == "lib2")
        let media = try #require(created["media"] as? [String: Any])
        #expect(media["autoDownloadEpisodes"] as? Bool == true)
        let metadata = try #require(media["metadata"] as? [String: Any])
        #expect(metadata["title"] as? String == "Revolutions" && metadata["author"] as? String == "Mike Duncan")
        #expect(metadata["feedUrl"] as? String == "https://example.com/revolutions.xml")
        #expect(metadata["imageUrl"] as? String == "https://example.com/cover.jpg")
        #expect(metadata["itunesId"] as? String == "703889772" && metadata["itunesArtistId"] as? String == "712379884")
        #expect(metadata["language"] as? String == "en" && metadata["type"] as? String == "serial")
        #expect(metadata["description"] as? String == "<p>A history of revolutions.</p>", "the directory has none: the feed's own")

        let download = try #require(server.requests.first { $0.url?.path().hasSuffix("/download-episodes") == true })
        let body = try #require(download.httpBody)
        let episodes = try #require(try JSONSerialization.jsonObject(with: body) as? [[String: Any]])
        #expect(episodes.map { $0["title"] as? String } == ["Newest"])
        #expect((episodes.first?["enclosure"] as? [String: Any])?["url"] as? String == "https://example.com/2.mp3", "the episode goes back as the feed gave it")

        // Already there: nothing more is sent.
        await model.add(podcast)
        #expect(server.requests(to: "/api/podcasts").count == 1)
    }

    /// A podcast's page lists the feed's episodes; adding afterwards doesn't read the feed again.
    @Test func readsTheFeedForThePodcastsPage() async throws {
        let server = PodcastStub.server()
        let model = Self.model(server)
        await model.search("revolutions")
        let podcast = try #require(model.results.first)

        await model.loadFeed(of: podcast)
        let feed = try #require(model.feeds[podcast.id])
        #expect(feed.metadata.link == "https://example.com" && feed.metadata.descriptionPlain == "A history of revolutions.")
        let episodes = feed.listed
        #expect(episodes.map(\.title) == ["Older", "Newest"], "an entry without a title isn't an episode")
        #expect(episodes.first?.duration == 754 && episodes.first?.descriptionPlain == "The first one.")
        #expect(episodes.first?.details.hasPrefix("12m • S1E1 • ") == true)
        #expect(episodes.last?.duration == 90 && episodes.last?.season == nil)

        await model.loadFeed(of: podcast)
        await model.add(podcast)
        #expect(server.requests(to: "/api/podcasts/feed").count == 1)
        #expect(model.isInLibrary(podcast))
    }

    /// A feed that can't be read is said, and reading it again works once the server can.
    @Test func aFeedThatFailsToLoadIsSaidAndCanBeTriedAgain() async throws {
        let down = Flag()
        down.set()
        let model = Self.model(PodcastStub.server(feedDown: down))
        await model.search("revolutions")
        let podcast = try #require(model.results.first)

        await model.loadFeed(of: podcast)
        #expect(model.feeds[podcast.id] == nil)
        #expect(model.feedErrors[podcast.id] == "The server returned an error (502).")
        #expect(model.loadingFeeds.isEmpty)

        down.clear()
        await model.loadFeed(of: podcast)
        #expect(model.feeds[podcast.id] != nil)
        #expect(model.feedErrors[podcast.id] == nil)
    }

    /// A feed's address, a private one too, is read by the server, as its web app does when one
    /// is entered in its search; the podcast is added from the feed alone.
    @Test func findsAndAddsAPodcastByItsFeedsAddress() async throws {
        let server = PodcastStub.server()
        let model = Self.model(server)
        await model.load()
        let address = "https://example.com/private.xml?token=secret"
        await model.search(" \(address) ")
        #expect(server.requests(to: "/api/search/podcast").isEmpty, "the directory isn't asked")
        #expect(server.requests(to: "/api/podcasts/feed").first?.jsonBody?["rssFeed"] as? String == address)
        let podcast = try #require(model.results.first)
        #expect(model.results.count == 1 && model.searchedFor == address)
        #expect(podcast.title == "Revolutions" && podcast.artistName == "Mike Duncan" && podcast.descriptionPlain == "A history of revolutions.")
        #expect(podcast.artwork == nil, "the feed's picture can be anywhere: only the server fetches it")
        #expect(!model.isInLibrary(podcast))

        await model.loadFeed(of: podcast)
        await model.add(podcast)
        #expect(server.requests(to: "/api/podcasts/feed").count == 1, "the feed is read once")
        #expect(model.adding[podcast.id] == nil && model.isInLibrary(podcast))
        let media = try #require(server.requests(to: "/api/podcasts").first?.jsonBody?["media"] as? [String: Any])
        let metadata = try #require(media["metadata"] as? [String: Any])
        #expect(metadata["title"] as? String == "Revolutions" && metadata["author"] as? String == "Mike Duncan")
        #expect(metadata["feedUrl"] as? String == address)
        #expect(metadata["imageUrl"] as? String == "https://cdn.example.com/art.jpg")
        #expect(metadata["genres"] as? [String] == ["History"] && metadata["explicit"] as? Bool == true)
        #expect(metadata["itunesId"] as? String == "" && metadata["itunesArtistId"] as? String == "" && metadata["itunesPageUrl"] as? String == "")
        #expect(metadata["description"] as? String == "<p>A history of revolutions.</p>")
        #expect(metadata["language"] as? String == "en" && metadata["type"] as? String == "serial")
    }

    /// Only admins have feeds read; a feed the server can't read, or one without a title, finds nothing.
    @Test func aFeedsAddressNeedsAnAdminAndAFeed() async throws {
        let readerServer = PodcastStub.server(type: "user")
        let reader = Self.model(readerServer)
        await reader.load()
        await reader.search("https://example.com/feed.xml")
        #expect(reader.errorMessage == "Only an admin of this server can add a podcast by its feed's address.")
        #expect(reader.results.isEmpty && readerServer.requests(to: "/api/podcasts/feed").isEmpty)

        let model = Self.model(PodcastStub.server())
        await model.search("https://example.com/missing.xml")
        #expect(model.errorMessage == "Your server couldn't read a podcast feed at this address.")
        #expect(model.results.isEmpty)

        await model.search("https://example.com/untitled.xml")
        #expect(model.errorMessage == nil && model.results.isEmpty && model.searchedFor == "https://example.com/untitled.xml")
    }

    @Test(arguments: [
        ("https://example.com/feed.xml?token=a", true), ("HTTP://example.com/rss", true),
        ("revolutions", false), ("https://", false), ("ftp://example.com/feed", false), ("example.com/feed.xml", false),
    ])
    func feedAddresses(query: String, isAddress: Bool) {
        #expect((PodcastSearchModel.feedAddress(query) != nil) == isAddress)
    }

    @Test(arguments: [("754", 754.0), ("12:34", 754.0), ("1:02:03", 3723.0)])
    func feedLengths(text: String, seconds: Double) {
        #expect(FeedEpisode.seconds(text) == seconds)
    }

    @Test func aFeedLengthThatIsNotOneIsLeftOut() {
        #expect(FeedEpisode.seconds("") == nil)
        #expect(FeedEpisode.seconds("soon") == nil)
        #expect(FeedEpisode.seconds("0") == nil)
    }

    @Test func onlyAdminsMayAddAndFailuresAreSaid() async throws {
        let reader = Self.model(PodcastStub.server(type: "user"))
        await reader.load()
        #expect(reader.canAdd == false)

        let refusing = PodcastStub.server(create: 400)
        let model = Self.model(refusing)
        await model.search("revolutions")
        let podcast = try #require(model.results.first)
        await model.add(podcast)
        // The server's "Invalid podcast path" means it couldn't create the folder: said plainly.
        #expect(model.adding[podcast.id] == .failed("Your server couldn't create the folder “/podcasts/Revolutions”. Audiobookshelf must be able to create folders in its podcast library's folder; check how that folder is set up on the server."))
        #expect(!model.isInLibrary(podcast))

        // Any other refusal is passed on in the server's own words.
        let other = Self.model(PodcastStub.server(create: 409))
        await other.search("revolutions")
        await other.add(podcast)
        #expect(other.adding[podcast.id] == .failed("The server returned an error (409): Podcast already exists."))

        let noFeed = try #require(model.results.last)
        await model.add(noFeed)
        #expect(model.adding[noFeed.id] == .failed("This podcast has no feed to follow."))
        #expect(refusing.requests(to: "/api/podcasts").count == 1)
    }

    @Test(arguments: [
        ("Revolutions", "Revolutions"),
        ("Serial: Season One", "Serial - Season One"),
        ("What/Why? <A> \"B\" | C*", "WhatWhy A B C"),
        ("  Spaced   out \n title. ", "Spaced out title"),
        ("..", ""),
    ])
    func folderNames(title: String, folder: String) {
        #expect(PodcastDirectory.folderName(for: title) == folder)
    }
}

/// What Audiobookshelf itself does for a podcast, changed from its Show Settings.
@Suite struct PodcastServerSettingsTests {
    @Test func readsTheServersSettingsAndItsDefaults() throws {
        let podcast = try Fixture.decode(LibraryItem.self, "podcast-expanded")
        let settings = PodcastServerSettings(of: podcast)
        #expect(settings.autoDownloadEpisodes == (podcast.media.autoDownloadEpisodes ?? false))
        #expect(settings.autoDownloadSchedule == (podcast.media.autoDownloadSchedule ?? "0 * * * *"))
        #expect(settings.maxNewEpisodesToDownload == (podcast.media.maxNewEpisodesToDownload ?? 3))
        #expect(settings.maxEpisodesToKeep == (podcast.media.maxEpisodesToKeep ?? 0))

        // A value set in the web app that isn't on offer stays a choice.
        #expect(PodcastServerCard.choices([1, 3, 5], with: 3) == [1, 3, 5])
        #expect(PodcastServerCard.choices([1, 3, 5], with: 7) == [1, 3, 5, 7])
    }

    @Test func sendsAChangeAndAsksForALook() async throws {
        let server = StubServer { request in
            switch (request.httpMethod ?? "GET", request.url!.path()) {
            case ("PATCH", "/api/items/pod1/media"): (200, StubServer.json(["updated": true]))
            case ("GET", "/api/podcasts/pod1/checknew"): (200, StubServer.json(["episodes": [["title": "New one"], ["title": "Another"]]]))
            default: (404, Data())
            }
        }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        var settings = PodcastServerSettings(of: try Fixture.decode(LibraryItem.self, "podcast-expanded"))
        settings.autoDownloadEpisodes = true
        settings.autoDownloadSchedule = "0 */6 * * *"
        settings.maxNewEpisodesToDownload = 5
        settings.maxEpisodesToKeep = 25

        try await client.updatePodcast("pod1", to: settings)
        let body = try #require(server.requests(to: "/api/items/pod1/media").first?.jsonBody)
        #expect(body["autoDownloadEpisodes"] as? Bool == true && body["autoDownloadSchedule"] as? String == "0 */6 * * *")
        #expect(body["maxNewEpisodesToDownload"] as? Int == 5 && body["maxEpisodesToKeep"] as? Int == 25)

        #expect(try await client.checkNewEpisodes(of: "pod1", limit: 5) == 2)
        #expect(server.requests(to: "/api/podcasts/pod1/checknew").first?.url?.query() == "limit=5")
    }
}

extension LiveServerTests {
    /// The server takes a podcast's settings as Cabs sends them and gives them back.
    @Test func aPodcastsServerSettingsRoundTrip() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let podcasts = try #require(try await client.libraries().first { $0.mediaType == .podcast })
        let show = try #require(try await client.allItems(in: podcasts.id).first { $0.title == "Signal and Noise" })
        let before = PodcastServerSettings(of: try await client.item(show.id))

        var changed = before
        changed.maxNewEpisodesToDownload = before.maxNewEpisodesToDownload == 5 ? 3 : 5
        changed.maxEpisodesToKeep = 50
        try await client.updatePodcast(show.id, to: changed)
        #expect(PodcastServerSettings(of: try await client.item(show.id)) == changed)

        // No feed to look at: the server says so.
        await #expect(throws: CabsError.server(status: 400, reason: "Podcast has no rss feed url")) {
            _ = try await client.checkNewEpisodes(of: show.id, limit: 1)
        }

        try await client.updatePodcast(show.id, to: before)
        #expect(PodcastServerSettings(of: try await client.item(show.id)) == before)
    }
}

@MainActor
@Suite(.serialized) struct PreferencesTests {
    @Test func defaultsAndChanges() {
        let defaults = UserDefaults.standard
        let keys = [Preferences.skipBackKey, Preferences.skipForwardKey, Preferences.defaultRateKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        keys.forEach(defaults.removeObject)

        #expect(Preferences.skipBack == 15 && Preferences.skipForward == 30)
        #expect(Preferences.defaultRate == 1)

        defaults.set(10.0, forKey: Preferences.skipBackKey)
        defaults.set(45.0, forKey: Preferences.skipForwardKey)
        defaults.set(1.5, forKey: Preferences.defaultRateKey)
        let server = StubServer { _ in (200, Data()) }
        let player = Player.forTests(APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport))
        #expect(player.skipBackSeconds == 10)
        #expect(player.skipForwardSeconds == 45)
        #expect(player.rate == 1.5)
    }
}

/// Settings › About names the build that is installed, from the bundle's Info.plist.
@Suite struct AboutTests {
    @Test func versionAndBuildFromTheBundle() {
        #expect(About.version(["CFBundleShortVersionString": "0.2.0", "CFBundleVersion": "5"]) == "0.2.0 (5)")
        #expect(About.version(["CFBundleShortVersionString": "0.2.0"]) == "0.2.0")
        #expect(About.version(["CFBundleVersion": "5"]) == nil)
        #expect(About.version(nil) == nil)
    }
}

/// Settings › Share diagnostic log sends what Cabs logged since it started, as text, with
/// private values still redacted.
@Suite struct DiagnosticLogTests {
    @Test func textHoldsThisLaunchsEntries() throws {
        let marker = UUID().uuidString, secret = "secret-\(UUID().uuidString)"
        Logger.network.error("GET /api/\(marker, privacy: .public) failed for \(secret)")

        let text = try DiagnosticLog.text()

        #expect(text.hasPrefix("Cabs "))
        #expect(text.contains("network error: GET /api/\(marker) failed for "))
        #expect(!text.contains(secret))
    }
}

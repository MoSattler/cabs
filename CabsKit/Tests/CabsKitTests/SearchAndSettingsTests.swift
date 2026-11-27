import Foundation
import Testing
@testable import CabsKit

/// What the server answers in the podcast search tests: an admin's view, nothing subscribed
/// yet, and a feed with two episodes.
enum PodcastStub {
    static let search = StubServer.json([
        [
            "id": 703_889_772, "artistId": 712_379_884, "title": "Revolutions", "artistName": "Mike Duncan",
            "description": "<p>History.</p>", "descriptionPlain": "History.", "releaseDate": "2025-06-30T01:34:00Z",
            "genres": ["Podcasts", "History"], "cover": "https://example.com/cover.jpg", "trackCount": 400,
            "feedUrl": "https://example.com/revolutions.xml", "pageUrl": "https://example.com/page", "explicit": false,
        ],
        ["id": 2, "title": "No Feed"],
    ])
    static let libraries = StubServer.json(["libraries": [
        ["id": "lib1", "name": "Audiobooks", "mediaType": "book", "folders": [["id": "f1", "fullPath": "/audiobooks"]]],
        ["id": "lib2", "name": "Podcasts", "mediaType": "podcast", "folders": [["id": "f2", "fullPath": "/podcasts"]]],
    ]])
    static let feed = StubServer.json(["podcast": ["metadata": ["language": "en", "type": "serial"], "episodes": [
        ["title": "Older", "publishedAt": 1000, "enclosure": ["url": "https://example.com/1.mp3"]],
        ["title": "Newest", "publishedAt": 2000, "enclosure": ["url": "https://example.com/2.mp3"]],
    ]]])

    static func server(type: String = "admin", create: Int = 200) -> StubServer {
        StubServer { request in
            switch (request.httpMethod ?? "GET", request.url?.path() ?? "") {
            case ("POST", "/api/authorize"): (200, StubServer.json(["user": ["id": "u1", "username": "reader", "type": type]]))
            case ("GET", "/api/libraries"): (200, libraries)
            case ("GET", "/api/libraries/lib2/items"): (200, StubServer.json(["results": [], "total": 0]))
            case ("GET", "/api/search/podcast"): (200, search)
            case ("POST", "/api/podcasts/feed"): (200, feed)
            case ("POST", "/api/podcasts"): (create, create == 200 ? try Fixture.data("podcast-expanded") : Data())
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

        let download = try #require(server.requests.first { $0.url?.path().hasSuffix("/download-episodes") == true })
        let body = try #require(download.httpBody)
        let episodes = try #require(try JSONSerialization.jsonObject(with: body) as? [[String: Any]])
        #expect(episodes.map { $0["title"] as? String } == ["Newest"])
        #expect((episodes.first?["enclosure"] as? [String: Any])?["url"] as? String == "https://example.com/2.mp3", "the episode goes back as the feed gave it")

        // Already there: nothing more is sent.
        await model.add(podcast)
        #expect(server.requests(to: "/api/podcasts").count == 1)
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
        #expect(model.adding[podcast.id] == .failed("The server returned an error (400)."))
        #expect(!model.isInLibrary(podcast))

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

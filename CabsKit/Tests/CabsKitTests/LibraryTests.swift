import Foundation
import Testing
@testable import CabsKit

/// Responses captured from Audiobookshelf 2.38.0 with scripts/dev-server.sh's sample media.
enum Fixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
        try JSONDecoder().decode(type, from: data(name))
    }
}

@Suite struct LibraryDecodingTests {
    @Test func itemsPage() throws {
        let page = try Fixture.decode(ItemsPage.self, "items-page")
        #expect(page.total == 4)
        #expect(page.results.map(\.title) == ["Pride and Prejudice", "A Study in Scarlet", "Moby-Dick", "Frankenstein"])
        let study = page.results[1]
        #expect(study.mediaType == .book)
        #expect(study.author == "Arthur Conan Doyle")
        #expect(study.series == "Sherlock Holmes #1")
        #expect(study.narrator == nil)
        #expect(study.hasCover)
        #expect(page.results[3].hasCover == false)
    }

    @Test func expandedBook() throws {
        let book = try Fixture.decode(LibraryItem.self, "book-expanded")
        #expect(book.title == "Pride and Prejudice")
        #expect(book.narrator == "LibriVox Volunteers")
        #expect(book.media.duration == 135)
        #expect(book.media.chapters?.map(\.title) == ["Chapter 1", "Chapter 2", "Chapter 3"])
        #expect(book.media.chapters?.last?.end == 135)
    }

    @Test func expandedPodcast() throws {
        let podcast = try Fixture.decode(LibraryItem.self, "podcast-expanded")
        #expect(podcast.mediaType == .podcast)
        #expect(podcast.author == "Signal and Noise")
        let episodes = try #require(podcast.media.episodes)
        #expect(episodes.count == 2)
        #expect(episodes.allSatisfy { $0.publishedDate != nil && $0.duration == 40 })
    }

    @Test func personalizedShelvesSkipSeriesAndAuthors() throws {
        let book = try Fixture.decode([Shelf].self, "book-personalized")
        #expect(book.map(\.id) == ["continue-listening", "recently-added", "recent-series", "discover", "newest-authors"])
        #expect(book.first?.items.map(\.title) == ["Pride and Prejudice"])
        #expect(book.first { $0.id == "recent-series" }?.items.isEmpty == true)

        let podcast = try Fixture.decode([Shelf].self, "podcast-personalized")
        let newest = try #require(podcast.first { $0.id == "newest-episodes" })
        #expect(newest.items.first?.recentEpisode?.title == "Ep. 216: The Night Ferry")
    }

    /// Several episodes of one show in a shelf share the show's id; each still needs its own tile.
    @Test func episodesOfOneShowAreToldApartInLists() throws {
        let podcast = try Fixture.decode([Shelf].self, "podcast-personalized")
        let newest = try #require(podcast.first { $0.id == "newest-episodes" })
        #expect(Set(newest.items.map(\.id)).count == 2, "five episodes of two shows")
        #expect(Set(newest.items.map(\.listID)).count == newest.items.count)
        let show = try #require(podcast.first { $0.id == "recently-added" }?.items.first)
        #expect(show.listID == show.id)
    }

    @Test func progress() throws {
        let progress = try Fixture.decode(MePayload.self, "me").mediaProgress
        let first = try #require(progress.first)
        #expect(first.episodeId == nil)
        #expect(first.currentTime == 60)
        #expect(first.remaining == 75)
    }

    @Test(arguments: [(45.0, "45s"), (59.6, "1m"), (2880, "48m"), (25_320, "7h 02m"), (36_000, "10h 00m")])
    func durations(seconds: Double, text: String) {
        #expect(Format.duration(seconds) == text)
    }
}

@Suite struct LibraryEndpointTests {
    @Test func itemsAsksForNewestFirstPage() async throws {
        let server = StubServer { _ in (200, try Fixture.data("items-page")) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)

        let page = try await client.items(in: "lib1", page: 2, limit: 60)

        #expect(page.results.count == 4)
        let url = try #require(server.requests.first?.url)
        #expect(url.path() == "/api/libraries/lib1/items")
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(query == ["minified": "1", "sort": "addedAt", "desc": "1", "limit": "60", "page": "2"])
    }

    @Test func continueListeningPicksThatShelf() async throws {
        let server = StubServer { _ in (200, try Fixture.data("book-personalized")) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)

        #expect(try await client.continueListening(in: "lib1").map(\.title) == ["Pride and Prejudice"])
    }

    @Test func progressIsKeyedByItemAndEpisode() async throws {
        let server = StubServer { _ in (200, try Fixture.data("me")) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)

        let progress = try await client.mediaProgress()
        let book = try Fixture.decode(LibraryItem.self, "book-expanded")
        #expect(progress[ProgressKey(itemID: book.id)]?.currentTime == 60)
    }

    @Test func coverAsksForTheWidth() async throws {
        let server = StubServer { _ in (200, Data([0xFF, 0xD8])) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let book = try Fixture.decode(LibraryItem.self, "book-expanded")

        let data = try await client.cover(of: book, width: 400)

        #expect(data == Data([0xFF, 0xD8]))
        let request = try #require(server.requests.first)
        #expect(request.url?.path() == "/api/items/\(book.id)/cover")
        #expect(request.url?.query() == "width=400", "only documented parameters")
    }

    @Test func coverIsNilWithoutOne() async throws {
        let server = StubServer { _ in (404, Data()) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let page = try Fixture.decode(ItemsPage.self, "items-page")

        #expect(try await client.cover(of: page.results[3], width: 400) == nil) // no coverPath: no request
        #expect(server.requests.isEmpty)
        #expect(try await client.cover(of: page.results[0], width: 400) == nil) // 404
    }
}

@MainActor
@Suite struct LibraryModelTests {
    /// Two libraries; the book library has `total` items served `pageSize` at a time.
    private func server(total: Int, firstLibraryDelay: Duration = .zero) -> StubServer {
        StubServer { request in
            let path = request.url!.path()
            let query = request.url!.query() ?? ""
            switch path {
            case "/api/libraries":
                return (200, StubServer.libraries)
            case "/api/me":
                return (200, try Fixture.data("me"))
            case let p where p.hasSuffix("/personalized"):
                return (200, p.contains("lib1") ? try Fixture.data("book-personalized") : StubServer.json([]))
            case let p where p.hasSuffix("/items"):
                if p.contains("lib1") { try await Task.sleep(for: firstLibraryDelay) }
                let page = Int(query.components(separatedBy: "page=").last ?? "0") ?? 0
                let template = try JSONSerialization.jsonObject(with: Fixture.data("items-page")) as! [String: Any]
                let item = (template["results"] as! [[String: Any]])[1]
                let start = page * LibraryModel.pageSize
                let results = (start..<min(start + LibraryModel.pageSize, total)).map { index in
                    item.merging(["id": "\(p.contains("lib1") ? "book" : "show")-\(index)"]) { $1 }
                }
                return (200, StubServer.json(["results": results, "total": total]))
            default:
                return (404, Data())
            }
        }
    }

    private func model(_ server: StubServer) -> LibraryModel {
        LibraryModel(client: APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport))
    }

    @Test func opensPreferredLibraryElseFirst() async {
        let model = model(server(total: 3))
        await model.load(preferring: "lib2")
        #expect(model.selectedLibrary?.name == "Podcasts")

        let other = self.model(server(total: 3))
        await other.load(preferring: "gone")
        #expect(other.selectedLibrary?.name == "Audiobooks")
        #expect(other.items.count == 3)
        #expect(other.continueListening.map(\.title) == ["Pride and Prejudice"])
        #expect(other.progress(for: other.continueListening[0])?.currentTime == 60)
    }

    @Test func loadsNextPageOnlyAtTheEnd() async throws {
        let model = model(server(total: 130))
        await model.load(preferring: nil)
        #expect(model.items.count == 60)

        await model.loadMore(after: model.items[10])
        #expect(model.items.count == 60)

        await model.loadMore(after: try #require(model.items.last))
        await model.loadMore(after: try #require(model.items.last))
        #expect(model.items.count == 130)
        #expect(Set(model.items.map(\.id)).count == 130)

        await model.loadMore(after: try #require(model.items.last))
        #expect(model.items.count == 130)
    }

    @Test func aFailedSwitchCanBeTriedAgain() async {
        let failing = Flag()
        let base = server(total: 2)
        let flaky = StubServer { request in
            if failing.isSet, request.url!.path().contains("lib2") { throw URLError(.timedOut) }
            let (data, response) = try await base.transport(request)
            return ((response as! HTTPURLResponse).statusCode, data)
        }
        let model = model(flaky)
        await model.load(preferring: "lib1")

        failing.set()
        await model.select("lib2")
        #expect(model.selectedLibrary?.name == "Audiobooks")
        #expect(model.errorMessage != nil)

        failing.clear()
        await model.select("lib2")
        #expect(model.selectedLibrary?.name == "Podcasts")
        #expect(model.errorMessage == nil)
    }

    @Test func latestSelectionWins() async {
        let model = model(server(total: 2, firstLibraryDelay: .milliseconds(200)))
        await model.load(preferring: "lib2")

        async let slow: Void = model.select("lib1")
        try? await Task.sleep(for: .milliseconds(20))
        await model.select("lib2")
        await slow

        #expect(model.selectedLibrary?.name == "Podcasts")
        #expect(model.items.allSatisfy { $0.id.hasPrefix("show-") })
    }
}

@MainActor
@Suite struct HTMLTextTests {
    @Test func readsFeedHTMLAsText() {
        let html = "<p>We ride the <strong>last</strong> crossing &amp; talk to the crew.</p><p>It&#8217;s cold.</p>"
        let text = HTMLText.plain(html)
        #expect(text.contains("We ride the last crossing & talk to the crew."))
        #expect(text.contains("It’s cold."))
        #expect(!text.contains("<") && !text.contains("&amp;"))
        #expect(HTMLText.plain("Plain already") == "Plain already")
    }
}

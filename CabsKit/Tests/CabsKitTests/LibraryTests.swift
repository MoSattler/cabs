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

    @Test(arguments: [(0, "Today"), (1, "Yesterday"), (3, "3 days ago"), (6, "6 days ago"), (9, "18 November")])
    func relativeDays(daysAgo: Int, text: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 14)))
        let date = try #require(calendar.date(byAdding: .day, value: -daysAgo, to: now)).addingTimeInterval(-6 * 3600)
        #expect(Format.relativeDay(date, now: now, calendar: calendar, locale: Locale(identifier: "en_GB")) == text)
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

    @Test func allItemsAsksForEverything() async throws {
        let server = StubServer { _ in (200, try Fixture.data("items-page")) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)

        let items = try await client.allItems(in: "lib1")

        #expect(items.count == 4)
        #expect(items.first { $0.title == "A Study in Scarlet" }?.sortTitle == "Study in Scarlet, A")
        let url = try #require(server.requests.first?.url)
        #expect(url.path() == "/api/libraries/lib1/items")
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(query == ["minified": "1", "limit": "0"])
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
    /// Two libraries: four books and two podcasts.
    private func server(failing: Flag = Flag()) -> StubServer {
        StubServer { request in
            let path = request.url!.path()
            if failing.isSet { throw URLError(.timedOut) }
            switch path {
            case "/api/libraries":
                return (200, StubServer.libraries)
            case "/api/libraries/lib1/items":
                return (200, try Fixture.data("items-page"))
            case "/api/libraries/lib2/items":
                let shelves = try JSONSerialization.jsonObject(with: Fixture.data("podcast-personalized")) as! [[String: Any]]
                let shows = shelves.first { $0["id"] as? String == "recently-added" }!["entities"]!
                return (200, StubServer.json(["results": shows, "total": 2]))
            default:
                return (404, Data())
            }
        }
    }

    private func model(_ server: StubServer) -> LibraryModel {
        LibraryModel(client: APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport))
    }

    @Test func booksAndPodcastsMakeOneAlphabeticalList() async {
        let server = server()
        let model = model(server)
        #expect(!model.hasLoaded)
        await model.load()

        // "A Study in Scarlet" is filed under S, as the server files it.
        #expect(model.items.map(\.title) == ["Field Notes Radio", "Frankenstein", "Moby-Dick", "Pride and Prejudice", "Signal and Noise", "A Study in Scarlet"])
        #expect(model.hasLoaded && model.errorMessage == nil)
        let itemRequests = server.requests(to: "/api/libraries/lib1/items") + server.requests(to: "/api/libraries/lib2/items")
        #expect(itemRequests.count == 2)
        #expect(itemRequests.allSatisfy { $0.url?.query()?.contains("limit=0") == true }, "everything, not a page")
    }

    @Test func sectionsFollowTheLetterIndex() async {
        let model = model(server())
        await model.load()

        let sections = model.sections(matching: "")
        #expect(sections.map(\.id) == ["F", "M", "P", "S"])
        #expect(sections.last?.items.map(\.title) == ["Signal and Noise", "A Study in Scarlet"])
    }

    @Test(arguments: [("Moby-Dick", "M"), ("émile", "E"), ("  Zadig", "Z"), ("50+2", "#"), ("Ωmega", "#"), ("", "#")])
    func indexLetters(title: String, letter: String) {
        #expect(LibraryModel.indexLetter(for: title) == letter)
    }

    @Test func searchNarrowsByTitleOrAuthor() async {
        let model = model(server())
        await model.load()

        #expect(model.sections(matching: "MOBY").flatMap(\.items).map(\.title) == ["Moby-Dick"])
        #expect(model.sections(matching: " austen ").flatMap(\.items).map(\.title) == ["Pride and Prejudice"])
        #expect(model.sections(matching: "zzz").isEmpty)
    }

    @Test func theListCanBeNarrowedToBooksOrPodcasts() async {
        let model = model(server())
        await model.load()
        #expect(model.hasBothKinds)

        #expect(LibraryModel.Kind.allCases == [.podcasts, .books], "podcasts first")
        #expect(model.sections(matching: "", kind: .podcasts).flatMap(\.items).map(\.title) == ["Field Notes Radio", "Signal and Noise"])
        #expect(model.sections(matching: "", kind: .books).flatMap(\.items).map(\.title) == ["Frankenstein", "Moby-Dick", "Pride and Prejudice", "A Study in Scarlet"])
        // No choice (a server with one kind only): everything.
        #expect(model.sections(matching: "", kind: nil).flatMap(\.items).count == 6)
        // With a search: within the choice.
        #expect(model.sections(matching: "signal", kind: .podcasts).flatMap(\.items).map(\.title) == ["Signal and Noise"])
        #expect(model.sections(matching: "moby", kind: .podcasts).isEmpty)
    }

    @Test func aFailedRefreshKeepsTheList() async {
        let failing = Flag()
        let model = model(server(failing: failing))
        await model.load()

        failing.set()
        await model.load()
        #expect(model.items.count == 6)
        #expect(model.errorMessage != nil)

        failing.clear()
        await model.load()
        #expect(model.errorMessage == nil)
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

    @Test func keepsLinksAndFindsWrittenOutAddresses() throws {
        let linked = HTMLText.linked(#"<p>Read <a href="https://example.com/notes">the notes</a>.</p><p>More at https://example.org/more today.</p>"#)
        #expect(String(linked.characters).hasPrefix("Read the notes."))
        let links = linked.runs.compactMap { run in run.link.map { (String(linked[run.range].characters), $0.absoluteString) } }
        #expect(links.map(\.0) == ["the notes", "https://example.org/more"])
        #expect(links.map(\.1) == ["https://example.com/notes", "https://example.org/more"])
    }
}

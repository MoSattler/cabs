import Foundation
import Testing
@testable import CabsKit

@Suite struct SearchMergeTests {
    let books = try! Fixture.decode(ItemsPage.self, "items-page").results
    let show = try! Fixture.decode(LibraryItem.self, "podcast-expanded")

    @Test func mergesLibrariesAndDropsDuplicates() throws {
        let bookJSON = try JSONEncoder().encode(books[1])
        let payloads = try [
            #"{"book":[{"libraryItem":\#(String(decoding: bookJSON, as: UTF8.self))}],"series":[{"series":{"name":"Sherlock Holmes"},"books":[\#(String(decoding: bookJSON, as: UTF8.self))]}],"authors":[{"name":"Arthur Conan Doyle"},{"name":"Arthur Conan Doyle"}]}"#,
            #"{"podcast":[],"episodes":[]}"#,
        ].map { try JSONDecoder().decode(SearchPayload.self, from: Data($0.utf8)) }

        let results = SearchModel.merge(payloads)

        #expect(results.books.map(\.title) == ["A Study in Scarlet"], "the series' book is the same book")
        #expect(results.series == ["Sherlock Holmes"])
        #expect(results.authors == ["Arthur Conan Doyle"])
        #expect(results.podcasts.isEmpty && results.episodes.isEmpty)
    }
}

@MainActor
@Suite(.serialized) struct PreferencesTests {
    @Test func defaultsAndChanges() {
        let defaults = UserDefaults.standard
        let keys = [Preferences.skipBackKey, Preferences.skipForwardKey, Preferences.defaultRateKey, Preferences.removeFinishedDownloadsKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        keys.forEach(defaults.removeObject)

        #expect(Preferences.skipBack == 15 && Preferences.skipForward == 30)
        #expect(Preferences.defaultRate == 1)
        #expect(!Preferences.removeFinishedDownloads)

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

extension LiveServerTests {
    @MainActor
    @Test func searchesEveryLibrary() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let model = SearchModel(client: APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials)))

        await model.search("pride")
        #expect(model.results.books.map(\.title) == ["Pride and Prejudice"])

        await model.search("sherlock")
        #expect(model.results.series == ["Sherlock Holmes"])
        #expect(model.results.books.map(\.title).contains("A Study in Scarlet"))

        await model.search("shelley")
        #expect(model.results.authors == ["Mary Shelley"])

        await model.search("signal")
        #expect(model.results.podcasts.map(\.title) == ["Signal and Noise"])

        await model.search("night ferry")
        #expect(model.results.episodes.compactMap(\.recentEpisode?.title) == ["Ep. 216: The Night Ferry"])

        await model.search("zzzz-nothing")
        #expect(model.results.isEmpty && model.searchedFor == "zzzz-nothing" && model.errorMessage == nil)

        await model.search("a")
        #expect(model.results.isEmpty && model.searchedFor.isEmpty, "one letter doesn't search")
    }
}

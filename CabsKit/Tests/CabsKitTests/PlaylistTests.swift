import Foundation
import Testing
@testable import CabsKit

@Suite struct PlaylistTests {
    private let book = ProgressKey(itemID: "li_book"), episode = ProgressKey(itemID: "li_show", episodeID: "ep_1")

    private func server(status: Int = 200) -> StubServer {
        let playlist: [String: Any] = ["id": "pl_1", "libraryId": "lib2", "name": "Cabs Queue", "description": NSNull(), "createdAt": 1, "items": []]
        let one = StubServer.json(playlist), all = StubServer.json(["results": [playlist]])
        return StubServer { (status, $0.url!.path().hasSuffix("/lib2/playlists") ? all : one) }
    }

    private func client(_ server: StubServer) -> APIClient {
        APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
    }

    @Test func eachCallSendsWhatTheReferenceSays() async throws {
        let server = server(), client = client(server)

        #expect(try await client.playlists(in: "lib2").map(\.id) == ["pl_1"])
        #expect(try await client.playlist("pl_1")?.name == "Cabs Queue")
        _ = try await client.createPlaylist(in: "lib2", name: "Cabs Queue", description: "1, 3", of: [episode, book])
        _ = try await client.add(episode, toPlaylist: "pl_1")
        _ = try await client.remove(episode, fromPlaylist: "pl_1")
        _ = try await client.remove(book, fromPlaylist: "pl_1")
        _ = try await client.arrangePlaylist("pl_1", as: [book, episode], description: "2, 4")

        #expect(server.requests.map { "\($0.httpMethod!) \($0.url!.path())" } == [
            "GET /api/libraries/lib2/playlists", "GET /api/playlists/pl_1", "POST /api/playlists", "POST /api/playlists/pl_1/item",
            "DELETE /api/playlists/pl_1/item/li_show/ep_1", "DELETE /api/playlists/pl_1/item/li_book", "PATCH /api/playlists/pl_1",
        ])
        let sentEpisode = ["libraryItemId": "li_show", "episodeId": "ep_1"], sentBook = ["libraryItemId": "li_book"]
        let bodies = server.requests.map { $0.jsonBody as NSDictionary? }
        #expect(bodies[2] == ["libraryId": "lib2", "name": "Cabs Queue", "description": "1, 3", "items": [sentEpisode, sentBook]] as NSDictionary)
        #expect(bodies[3] == sentEpisode as NSDictionary)
        #expect(bodies[6] == ["description": "2, 4", "items": [sentBook, sentEpisode]] as NSDictionary)
    }

    /// Only a 404 says that a playlist is gone.
    @Test func onlyA404SaysAPlaylistIsGone() async throws {
        #expect(try await client(server(status: 404)).playlist("pl_1") == nil)
        await #expect(throws: CabsError.server(status: 503)) { try await client(server(status: 503)).playlist("pl_1") }
    }
}

/// What syncing the Queue through playlists relies on.
extension LiveServerTests {
    private func signedIn(as username: String? = nil) async throws -> APIClient {
        let credentials = try await auth.login(server: config.url, username: username ?? config.username, password: config.password)
        return APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
    }

    /// The sample podcasts' library and episodes, with nothing left over from another test.
    private func episodes(_ client: APIClient) async throws -> (library: String, keys: [ProgressKey]) {
        let library = try #require(try await client.libraries().first { $0.mediaType == .podcast }).id
        try await client.removePlaylists(in: library)
        var keys: [ProgressKey] = []
        for show in try await client.allItems(in: library) {
            keys += try await client.item(show.id).media.episodes?.map { ProgressKey(itemID: show.id, episodeID: $0.id) } ?? []
        }
        return (library, keys)
    }

    @Test func aPlaylistKeepsItsOrder() async throws {
        let client = try await signedIn(), (library, keys) = try await episodes(client)
        let (a, b, c, d) = (keys[0], keys[1], keys[2], keys[3])

        let playlist = try await client.createPlaylist(in: library, name: "Cabs Queue", description: "1, 2, 4", of: [c, a, b])
        #expect(playlist.libraryId == library && playlist.name == "Cabs Queue" && playlist.description == "1, 2, 4")
        #expect(playlist.keys == [c, a, b])
        #expect(try await client.add(d, toPlaylist: playlist.id).keys == [c, a, b, d], "a new one goes to the end")
        let arranged = try await client.arrangePlaylist(playlist.id, as: [d, c, b, a], description: "1, 2, 3, 5")
        #expect(arranged.keys == [d, c, b, a] && arranged.description == "1, 2, 3, 5")
        #expect(try await client.playlist(playlist.id)?.keys == [d, c, b, a])
        #expect(try await client.playlists(in: library).first { $0.id == playlist.id }?.keys == [d, c, b, a])

        for (key, left) in [(c, [d, b, a]), (d, [b, a]), (a, [b]), (b, [])] {
            #expect(try await client.remove(key, fromPlaylist: playlist.id).keys == left)
        }
        #expect(try await client.playlist(playlist.id) == nil, "it goes with its last one")
        #expect(try await !client.playlists(in: library).contains { $0.id == playlist.id })
    }

    @Test func aPlaylistRefusesWhatIsWrong() async throws {
        let client = try await signedIn(), (library, keys) = try await episodes(client)
        let (a, b, c) = (keys[0], keys[1], keys[2])
        let playlist = try await client.createPlaylist(in: library, name: "Cabs Queue", description: "1, 2", of: [a, b])

        await #expect(throws: CabsError.server(status: 400, reason: "Item already in playlist")) { try await client.add(a, toPlaylist: playlist.id) }
        await #expect(throws: CabsError.server(status: 400, reason: "Episode not found in library item")) {
            try await client.add(ProgressKey(itemID: a.itemID, episodeID: "ep_gone"), toPlaylist: playlist.id)
        }
        await #expect(throws: CabsError.server(status: 404, reason: "Media item not found in playlist")) { try await client.remove(c, fromPlaylist: playlist.id) }
        await #expect(throws: CabsError.server(status: 400, reason: "Invalid playlist items. Length mismatch")) {
            try await client.arrangePlaylist(playlist.id, as: [b, a, c], description: "1, 2, 3")
        }
        #expect(try await client.playlist(playlist.id)?.keys == [a, b])
        #expect(try await client.playlist(playlist.id)?.description == "1, 2, 3", "saved before the refusal")

        // No refusal here: only what it says it has saved tells.
        #expect(try await client.arrangePlaylist(playlist.id, as: [a, c], description: "1, 2").keys == [b, a])
        try await client.removePlaylists(in: library)
    }

    /// Every account can have its own, and sees only that.
    @Test func aPlaylistIsTheAccountsOwn() async throws {
        struct User: Encodable { let username, password: String; let type = "user"; let isActive = true }
        struct Created: Decodable { struct User: Decodable { let id: String }; let user: User }
        let client = try await signedIn(), (library, keys) = try await episodes(client), name = "listener-\(UUID().uuidString.prefix(8))"
        let user = try await client.send("api/users", method: "POST", json: User(username: name, password: config.password)).decode(Created.self).user
        let other = try await signedIn(as: name)
        let playlist = try await client.createPlaylist(in: library, name: "Cabs Queue", description: "1", of: [keys[0]])

        #expect(try await other.playlists(in: library).isEmpty)
        await #expect(throws: CabsError.server(status: 403, reason: "Forbidden")) { try await other.playlist(playlist.id) }
        let own = try await other.createPlaylist(in: library, name: "Cabs Queue", description: "1", of: [keys[1]])
        #expect(try await other.arrangePlaylist(own.id, as: [keys[1]], description: "2").description == "2")
        #expect(try await !client.playlists(in: library).contains { $0.id == own.id })

        _ = try await client.send("api/users/\(user.id)", method: "DELETE")
        try await client.removePlaylists(in: library)
    }

    /// A playlist tells the Queue as much about a book or an episode as asking for each of them.
    @Test func aPlaylistHasAllTheQueueShows() async throws {
        let client = try await signedIn()
        try await client.removeQueue()
        for library in try await client.libraries() {
            var asked: [ProgressKey: MediaDetails] = [:]
            for item in try await client.allItems(in: library.id) {
                let full = try await client.item(item.id)
                let all = library.mediaType == .book ? [MediaDetails(item: full, episode: nil)] : full.media.episodes?.map { MediaDetails(item: item, episode: $0) }
                for details in all ?? [] { asked[details.entry.id] = details }
            }
            let playlist = try await client.createPlaylist(in: library.id, name: "Cabs Queue", description: "1", of: Array(asked.keys))

            #expect(playlist.items.count == asked.count)
            for item in playlist.items {
                #expect(MediaDetails(item: item.libraryItem, episode: item.episode) == asked[item.key])
            }
        }
        try await client.removeQueue()
    }

    /// A book that is taken off the server leaves its playlists. The numbers in the description stay.
    @Test func whatIsRemovedFromTheServerLeavesItsPlaylists() async throws {
        let client = try await signedIn()
        let library = try #require(try await client.libraries().first { $0.mediaType == .book }).id
        try await client.removePlaylists(in: library)
        let books = try await client.allItems(in: library), study = try #require(books.first { $0.title == "A Study in Scarlet" })
        let others = books.filter { $0.id != study.id }.map { ProgressKey(itemID: $0.id) }
        let playlist = try await client.createPlaylist(in: library, name: "Cabs Queue", description: "1, 2, 3", of: [others[0], ProgressKey(itemID: study.id), others[1]])

        try await client.removeItem(study.id, deletingFiles: false)
        let left = try #require(try await client.playlist(playlist.id))
        #expect(left.keys == [others[0], others[1]])
        #expect(left.description == "1, 2, 3")

        // As it was: a scan finds the files again.
        try await client.removePlaylists(in: library)
        _ = try await client.send("api/libraries/\(library)/scan", method: "POST")
        for _ in 0..<60 where try await client.allItems(in: library).count < books.count { try await Task.sleep(for: .milliseconds(500)) }
        #expect(try await client.allItems(in: library).count == books.count)
    }
}

extension Playlist {
    var keys: [ProgressKey] { items.map(\.key) }
}

extension APIClient {
    /// Takes what the tests left behind off a library.
    func removePlaylists(in libraryID: String) async throws {
        for playlist in try await playlists(in: libraryID) where playlist.name == "Cabs Queue" {
            _ = try await send("api/playlists/\(playlist.id)", method: "DELETE")
        }
    }

    /// Takes the Queue that a test left behind off the server.
    func removeQueue() async throws {
        for library in try await libraries() { try await removePlaylists(in: library.id) }
    }
}

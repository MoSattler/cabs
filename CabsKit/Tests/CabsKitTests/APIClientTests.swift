import Foundation
import Testing
@testable import CabsKit

@Suite struct APIClientTests {
    @Test func validTokenIsSentAsBearer() async throws {
        let server = StubServer { _ in (200, StubServer.libraries) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)

        let libraries = try await client.libraries()

        #expect(libraries.map(\.name) == ["Audiobooks", "Podcasts"])
        #expect(libraries.map(\.mediaType) == [.book, .podcast])
        #expect(server.requests.map(\.bearer) == ["access-1"])
    }

    @Test func onlyA404SaysSomethingIsGone() async throws {
        let server = StubServer { request in
            switch request.url!.path() {
            case "/api/items/li_book": (200, try Fixture.data("book-expanded"))
            case "/api/podcasts/li_show/episode/ep_kept": (200, StubServer.json(["id": "ep_kept", "libraryItemId": "li_show", "title": "Kept"]))
            case "/api/podcasts/li_show/episode/ep_down": (503, Data())
            default: (404, Data("Not Found".utf8))
            }
        }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)

        #expect(try await client.find(ProgressKey(itemID: "li_book")) == .book(Fixture.decode(LibraryItem.self, "book-expanded")))
        #expect(try await client.find(ProgressKey(itemID: "li_gone")) == .nothing)
        guard case .episode(let kept) = try await client.find(ProgressKey(itemID: "li_show", episodeID: "ep_kept")) else { Issue.record("not an episode"); return }
        #expect(kept.title == "Kept")
        #expect(try await client.find(ProgressKey(itemID: "li_show", episodeID: "ep_gone")) == .nothing)
        await #expect(throws: CabsError.server(status: 503)) {
            try await client.find(ProgressKey(itemID: "li_show", episodeID: "ep_down"))
        }
    }

    @Test func expiredTokenIsRefreshedAndRequestRetried() async throws {
        let server = RefreshScenario()
        let store = InMemoryCredentialStore(server.stub.credentials())
        let client = APIClient(credentials: server.stub.credentials(), store: store, transport: server.stub.transport)

        let libraries = try await client.libraries()

        #expect(libraries.count == 2)
        #expect(server.stub.requests.map { $0.url!.path() } == ["/api/libraries", "/auth/refresh", "/api/libraries"])
        #expect(server.stub.requests(to: "/auth/refresh").first?.value(forHTTPHeaderField: "x-refresh-token") == "refresh-1")
        #expect(server.stub.requests.last?.bearer == "access-2")
        #expect(store.load()?.accessToken == "access-2")
        #expect(store.load()?.refreshToken == "refresh-2")
    }

    @Test func concurrentExpiredRequestsShareOneRefresh() async throws {
        let server = RefreshScenario(refreshDelay: .milliseconds(100))
        let client = APIClient(credentials: server.stub.credentials(), store: InMemoryCredentialStore(), transport: server.stub.transport)

        try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<5 {
                group.addTask { try await client.libraries().count }
            }
            for try await count in group {
                #expect(count == 2)
            }
        }

        #expect(server.stub.requests(to: "/auth/refresh").count == 1)
    }

    @Test func rejectedRefreshEndsTheSession() async throws {
        let server = RefreshScenario(rejectRefresh: true)
        let store = InMemoryCredentialStore(server.stub.credentials())
        let expired = Flag()
        let client = APIClient(credentials: server.stub.credentials(), store: store, transport: server.stub.transport) {
            expired.set()
        }

        await #expect(throws: CabsError.sessionExpired) { try await client.libraries() }
        #expect(store.load() == nil)
        #expect(expired.isSet)
    }

    @Test func networkErrorDuringRefreshKeepsTheSession() async throws {
        let server = StubServer { request in
            if request.url?.path() == "/auth/refresh" { throw URLError(.notConnectedToInternet) }
            return (401, Data())
        }
        let store = InMemoryCredentialStore(server.credentials())
        let expired = Flag()
        let client = APIClient(credentials: server.credentials(), store: store, transport: server.transport) { expired.set() }

        await #expect { try await client.libraries() } throws: { error in
            if case .network = error as? CabsError { true } else { false }
        }
        #expect(store.load() != nil)
        #expect(!expired.isSet)
    }

    @Test func logoutSendsRefreshTokenAndClearsStore() async throws {
        let server = StubServer { _ in (200, StubServer.json(["redirect_url": NSNull()])) }
        let store = InMemoryCredentialStore(server.credentials())
        let client = APIClient(credentials: server.credentials(), store: store, transport: server.transport)

        await client.logout()

        let request = try #require(server.requests(to: "/logout").first)
        #expect(request.value(forHTTPHeaderField: "x-refresh-token") == "refresh-1")
        #expect(store.load() == nil)
    }

    /// The log gets the path alone: no server address, no query, and no playback session id,
    /// which until the session closes is all it takes to fetch its audio.
    @Test func loggedPathLeavesOutAddressQueryAndSessionID() {
        let base = URL(string: "https://abs.example.com/audiobookshelf")!

        #expect(loggedPath(of: base.appending(path: "api/items/li_1").appending(queryItems: [URLQueryItem(name: "q", value: "secret")]))
            == "/audiobookshelf/api/items/li_1")
        #expect(loggedPath(of: base.appending(path: "api/session/ps_1/sync")) == "/audiobookshelf/api/session/…/sync")
        #expect(loggedPath(of: base.appending(path: "public/session/ps_1/track/1")) == "/audiobookshelf/public/session/…/track/1")
        #expect(loggedPath(of: nil) == "")
    }
}

/// The device holds access-1/refresh-1 but the server only accepts access-2, which it issues
/// once in exchange for refresh-1: "access token expired, refresh token still good".
final class RefreshScenario: Sendable {
    let stub: StubServer

    init(refreshDelay: Duration = .zero, rejectRefresh: Bool = false) {
        let issued = Flag()
        stub = StubServer { request in
            if request.url?.path() == "/auth/refresh" {
                try await Task.sleep(for: refreshDelay)
                guard !rejectRefresh, request.value(forHTTPHeaderField: "x-refresh-token") == "refresh-1", issued.setIfUnset() else {
                    return (401, StubServer.json(["error": "Invalid refresh token"]))
                }
                return (200, StubServer.userPayload(access: "access-2", refresh: "refresh-2"))
            }
            return request.bearer == "access-2" ? (200, StubServer.libraries) : (401, Data("Unauthorized".utf8))
        }
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.withLock { value = true } }
    func clear() { lock.withLock { value = false } }

    /// Sets the flag; returns false if it was already set.
    func setIfUnset() -> Bool {
        lock.withLock {
            defer { value = true }
            return !value
        }
    }

    var isSet: Bool { lock.withLock { value } }
}

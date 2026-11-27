import Foundation
import Testing
@testable import CabsKit

/// Runs against a real Audiobookshelf server (see scripts/dev-server.sh). Skipped unless
/// ABS_TEST_URL, ABS_TEST_USERNAME and ABS_TEST_PASSWORD are set. Start the server with
/// ACCESS_TOKEN_EXPIRY=2 to exercise token refresh.
@Suite(.enabled(if: LiveServer.config != nil), .serialized)
struct LiveServerTests {
    let config = LiveServer.config!
    let auth = AuthService()

    @Test func statusIdentifiesServer() async throws {
        let status = try await auth.status(of: config.url)
        #expect(status.app == "audiobookshelf")
        #expect(status.allowsPasswordLogin)
    }

    @Test func wrongPasswordIsRejected() async throws {
        await #expect(throws: CabsError.invalidCredentials) {
            try await auth.login(server: config.url, username: config.username, password: "not-the-password")
        }
    }

    @Test func signInListRefreshAndSignOut() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let store = InMemoryCredentialStore(credentials)
        let client = APIClient(credentials: credentials, store: store)

        let libraries = try await client.libraries()
        #expect(Set(libraries.map(\.mediaType)) == [.book, .podcast])
        try await client.authorize()

        // Outlive the access token; the next call must refresh and rotate both tokens.
        try await Task.sleep(for: .seconds(3))
        _ = try await client.libraries()
        let rotated = try #require(store.load())
        #expect(rotated.accessToken != credentials.accessToken)
        #expect(rotated.refreshToken != credentials.refreshToken)

        await client.logout()
        #expect(store.load() == nil)
        await #expect(throws: CabsError.sessionExpired) { try await auth.refresh(rotated) }
    }

    /// M1's bar: every library, every item and every cover the server has can be loaded and decoded.
    @Test func browseEveryLibrary() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let progress = try await client.mediaProgress()

        let libraries = try await client.libraries()
        #expect(!libraries.isEmpty)
        for library in libraries {
            var items: [LibraryItem] = []
            var page = 0
            repeat {
                let next = try await client.items(in: library.id, page: page, limit: 2)
                items += next.results
                page += 1
                if items.count >= next.total || next.results.isEmpty { break }
            } while true
            #expect(!items.isEmpty, "library \(library.name) is empty")
            #expect(Set(items.map(\.id)).count == items.count)
            #expect(Set(try await client.allItems(in: library.id).map(\.id)) == Set(items.map(\.id)), "all at once is the same as page by page")
            _ = try await client.continueListening(in: library.id)

            for item in items {
                let detail = try await client.item(item.id)
                #expect(detail.mediaType == library.mediaType)
                switch library.mediaType {
                case .book: #expect(detail.media.chapters != nil, "\(item.title) has no chapter list")
                case .podcast: #expect(detail.media.episodes?.isEmpty == false, "\(item.title) has no episodes")
                }
                let cover = try await client.cover(of: item, width: 200)
                #expect((cover != nil) == item.hasCover, "\(item.title) cover")
            }
        }
        // The seeded progress: one book part-way, one episode finished, one part-way.
        #expect(progress.values.contains { $0.episodeId == nil && !$0.isFinished })
        #expect(progress.values.contains { $0.episodeId != nil && $0.isFinished })
    }

    /// The whole app below the views, as someone uses it: first launch, Connect screen mistakes,
    /// sign-in, relaunch from the Keychain, token expiry, then a sign-out from another device.
    @MainActor
    @Test func userJourney() async throws {
        // The real Keychain on macOS. An iOS test bundle without a host app has no Keychain
        // access; there the app's own Keychain use is covered by the UI test.
        #if os(macOS)
        let store: any CredentialStore = KeychainCredentialStore(service: "app.cabs.tests.\(UUID().uuidString)")
        #else
        let store: any CredentialStore = InMemoryCredentialStore()
        #endif
        defer { store.clear() }

        // First launch: nothing saved, so the Connect screen shows with no notice.
        let app = AppModel(store: store, storage: .temporary)
        await app.restore()
        guard case .signedOut(nil) = app.phase else { Issue.record("expected Connect screen, got \(app.phase)"); return }

        // Connect screen: unreachable address, then the real server, then a wrong password.
        let connect = ConnectModel(app: app)
        connect.address = "localhost:1"
        await connect.checkServer()
        #expect(connect.server == nil)
        #expect(connect.errorMessage != nil)

        connect.address = config.url.absoluteString
        await connect.checkServer()
        #expect(connect.server?.url == config.url)
        #expect(connect.isInsecure == (config.url.scheme == "http"))
        #expect(connect.errorMessage == nil)

        connect.username = config.username
        connect.password = "not-the-password"
        await connect.signIn()
        #expect(connect.errorMessage == CabsError.invalidCredentials.errorDescription)
        #expect(store.load() == nil)

        connect.password = config.password
        await connect.signIn()
        #expect(connect.errorMessage == nil)
        guard case .signedIn(let session) = app.phase else { Issue.record("not signed in"); return }
        let client = session.client
        #expect(try await client.libraries().count == 2)
        let saved = try #require(store.load())

        // Relaunch: a new AppModel picks the session up from the Keychain.
        let relaunched = AppModel(store: store, storage: .temporary)
        await relaunched.restore()
        guard case .signedIn(let restored) = relaunched.phase else { Issue.record("relaunch did not restore"); return }
        let restoredClient = restored.client
        #expect(restoredClient.username == config.username)

        // Access token expires; the Library tab's next load refreshes and saves the new pair.
        try await Task.sleep(for: .seconds(3))
        #expect(try await restoredClient.libraries().count == 2)
        let refreshed = try #require(store.load())
        #expect(refreshed.refreshToken != saved.refreshToken)

        // Signed out everywhere from another device: the next refresh fails and the app
        // returns to the Connect screen with a notice and an empty Keychain.
        let otherDevice = try await auth.login(server: config.url, username: config.username, password: config.password)
        var logoutAll = URLRequest(url: config.url.appending(path: "logout").appending(queryItems: [URLQueryItem(name: "allDevices", value: "1")]))
        logoutAll.httpMethod = "POST"
        logoutAll.setValue(otherDevice.refreshToken, forHTTPHeaderField: "x-refresh-token")
        _ = try await URLSession.shared.data(for: logoutAll)

        try await Task.sleep(for: .seconds(3))
        await #expect(throws: CabsError.sessionExpired) { try await restoredClient.libraries() }
        for _ in 0..<100 where !relaunched.isSignedOut {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard case .signedOut(let notice) = relaunched.phase else { Issue.record("still signed in after revocation"); return }
        #expect(notice == CabsError.sessionExpired.errorDescription)
        #expect(store.load() == nil)
    }
}

enum LiveServer {
    struct Config {
        let url: URL
        let username: String
        let password: String
    }

    static let config: Config? = {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["ABS_TEST_URL"], let username = env["ABS_TEST_USERNAME"], let password = env["ABS_TEST_PASSWORD"],
              let url = try? AuthService.serverURL(from: address)
        else { return nil }
        return Config(url: url, username: username, password: password)
    }()
}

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

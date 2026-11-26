import Foundation
import Testing
@testable import CabsKit

@Suite struct ServerAddressTests {
    @Test(arguments: [
        ("abs.home.arpa", "https://abs.home.arpa"),
        ("  https://abs.example.com/  ", "https://abs.example.com"),
        ("http://192.168.1.20:13378", "http://192.168.1.20:13378"),
        ("HTTPS://example.com/audiobookshelf/", "https://example.com/audiobookshelf"),
        ("example.com/abs?x=1#top", "https://example.com/abs"),
    ])
    func normalizes(input: String, expected: String) throws {
        #expect(try AuthService.serverURL(from: input).absoluteString == expected)
    }

    @Test(arguments: ["", "   ", "ftp://example.com", "https://"])
    func rejects(input: String) {
        #expect(throws: CabsError.invalidAddress) { try AuthService.serverURL(from: input) }
    }

    @Test func subpathIsKeptWhenBuildingRequests() throws {
        let base = try AuthService.serverURL(from: "https://example.com/audiobookshelf")
        let request = try URLRequest(url: base, path: "api/libraries", method: "GET")
        #expect(request.url?.absoluteString == "https://example.com/audiobookshelf/api/libraries")
    }
}

@Suite struct AuthServiceTests {
    @Test func statusAcceptsSupportedServer() async throws {
        let server = StubServer { _ in (200, StubServer.status()) }
        let status = try await AuthService(transport: server.transport).status(of: server.baseURL)
        #expect(status.serverVersion == "2.38.0")
        #expect(status.allowsPasswordLogin)
        #expect(server.requests.first?.url?.path() == "/status")
    }

    @Test func statusRejectsOtherServers() async {
        let server = StubServer { _ in (200, StubServer.json(["hello": "world"])) }
        await #expect(throws: CabsError.notAudiobookshelf) {
            try await AuthService(transport: server.transport).status(of: server.baseURL)
        }
    }

    @Test func statusRejectsUninitialisedServer() async {
        let server = StubServer { _ in (200, StubServer.status(isInit: false)) }
        await #expect(throws: CabsError.serverNotSetUp) {
            try await AuthService(transport: server.transport).status(of: server.baseURL)
        }
    }

    @Test func statusRejectsOldServer() async {
        let server = StubServer { _ in (200, StubServer.status(version: "2.25.1")) }
        await #expect(throws: CabsError.serverTooOld(version: "2.25.1")) {
            try await AuthService(transport: server.transport).status(of: server.baseURL)
        }
    }

    @Test(arguments: [("2.26.0", true), ("2.38.0", true), ("3.0", true), ("2.25.9", false), ("1.9.0", false), ("2.26.0-beta", true)])
    func versionCheck(version: String, supported: Bool) {
        #expect(AuthService.isSupported(version: version) == supported)
    }

    @Test func loginAsksForTokensInBody() async throws {
        let server = StubServer { _ in (200, StubServer.userPayload(access: "a", refresh: "r")) }
        let credentials = try await AuthService(transport: server.transport)
            .login(server: server.baseURL, username: "reader", password: "secret")

        let request = try #require(server.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/login")
        #expect(request.value(forHTTPHeaderField: "x-return-tokens") == "true")
        #expect(request.jsonBody?["username"] as? String == "reader")
        #expect(request.jsonBody?["password"] as? String == "secret")
        #expect(credentials == Credentials(serverURL: server.baseURL, userID: "u1", username: "reader", accessToken: "a", refreshToken: "r"))
    }

    @Test func loginMapsErrors() async {
        for (status, error) in [(401, CabsError.invalidCredentials), (429, .tooManyAttempts), (500, .server(status: 500))] {
            let server = StubServer { _ in (status, Data("nope".utf8)) }
            await #expect(throws: error) {
                try await AuthService(transport: server.transport).login(server: server.baseURL, username: "u", password: "p")
            }
        }
    }

    @Test func loginWithoutRefreshTokenIsRejected() async {
        let server = StubServer { _ in (200, StubServer.userPayload(access: "a", refresh: nil)) }
        await #expect(throws: CabsError.unexpectedResponse) {
            try await AuthService(transport: server.transport).login(server: server.baseURL, username: "u", password: "p")
        }
    }

    @Test func networkFailureBecomesNetworkError() async {
        let server = StubServer { _ in throw URLError(.cannotConnectToHost) }
        await #expect {
            try await AuthService(transport: server.transport).status(of: server.baseURL)
        } throws: { error in
            if case .network = error as? CabsError { true } else { false }
        }
    }
}

import Foundation
import Testing
@testable import CabsKit

@MainActor
@Suite struct AppModelTests {
    @Test func restoreWithoutSavedSessionShowsConnect() async {
        let app = AppModel(store: InMemoryCredentialStore(), storage: .temporary, transport: StubServer { _ in (500, Data()) }.transport)
        await app.restore()
        #expect(app.isSignedOut)
    }

    @Test func restoreWithExpiredSessionSignsOutWithNotice() async throws {
        let server = StubServer { _ in (401, Data()) }
        let store = InMemoryCredentialStore(server.credentials())
        let app = AppModel(store: store, storage: .temporary, transport: server.transport)

        await app.restore()
        try await waitUntil { app.isSignedOut }

        guard case .signedOut(let notice) = app.phase else { Issue.record("not signed out"); return }
        #expect(notice == CabsError.sessionExpired.errorDescription)
        #expect(store.load() == nil)
    }

    @Test func restoreOfflineStaysSignedIn() async {
        let server = StubServer { _ in throw URLError(.notConnectedToInternet) }
        let store = InMemoryCredentialStore(server.credentials())
        let app = AppModel(store: store, storage: .temporary, transport: server.transport)

        await app.restore()

        #expect(!app.isSignedOut)
        #expect(store.load() != nil)
    }

    @Test func connectFlowSignsInAndSavesCredentials() async throws {
        let server = StubServer { request in
            switch request.url?.path() {
            case "/status": (200, StubServer.status())
            case "/login": (200, StubServer.userPayload(access: "a", refresh: "r"))
            default: (404, Data())
            }
        }
        let store = InMemoryCredentialStore()
        let app = AppModel(store: store, storage: .temporary, transport: server.transport)
        let connect = ConnectModel(app: app)

        connect.address = "abs.test"
        await connect.checkServer()
        #expect(connect.server?.url == server.baseURL)
        #expect(connect.errorMessage == nil)

        connect.username = "reader"
        connect.password = "secret"
        await connect.signIn()

        #expect(connect.errorMessage == nil)
        #expect(connect.password.isEmpty)
        #expect(!app.isSignedOut)
        #expect(store.load()?.refreshToken == "r")
    }

    @Test func connectExplainsServerWithoutSignInMethods() async {
        let server = StubServer { _ in (200, StubServer.status(authMethods: [])) }
        let connect = ConnectModel(app: AppModel(store: InMemoryCredentialStore(), storage: .temporary, transport: server.transport))

        connect.address = "abs.test"
        await connect.checkServer()

        #expect(connect.server == nil)
        #expect(connect.errorMessage == CabsError.passwordLoginDisabled.errorDescription)
    }

    @Test func editingAddressForgetsFoundServer() async {
        let server = StubServer { _ in (200, StubServer.status()) }
        let connect = ConnectModel(app: AppModel(store: InMemoryCredentialStore(), storage: .temporary, transport: server.transport))
        connect.address = "http://abs.test"
        await connect.checkServer()
        #expect(connect.isInsecure)

        connect.address = "https://other.test"

        #expect(connect.server == nil)
        #expect(!connect.isInsecure)
    }

    @Test func signOutTellsServerAndForgetsSession() async throws {
        let server = StubServer { _ in (200, StubServer.json(["redirect_url": NSNull()])) }
        let store = InMemoryCredentialStore()
        let app = AppModel(store: store, storage: .temporary, transport: server.transport)
        try app.didSignIn(server.credentials())

        await app.signOut()

        #expect(app.isSignedOut)
        #expect(store.load() == nil)
        #expect(server.requests(to: "/logout").count == 1)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

extension AppModel {
    var isSignedOut: Bool {
        if case .signedOut = phase { true } else { false }
    }
}

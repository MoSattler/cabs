import Foundation
import Testing
@testable import CabsKit

@Suite struct SSOTests {
    @Test func pkceChallengeIsBase64URLSHA256() {
        // Expected value computed independently with Python's hashlib.
        #expect(SSOSignIn.challenge(for: "dBjftJeZ4CVP-mJ92K1a5wHw3D06dhDZq1cpdOkD-a8") == "6xttHMabLwSjZ3Tzkg1u_T1uyFEuJaMKltcR2hYa2cA")
    }

    @Test func eachSignInHasFreshStateAndVerifier() {
        let a = SSOSignIn(server: URL(string: "https://abs.test")!)
        let b = SSOSignIn(server: URL(string: "https://abs.test")!)
        #expect(a.state != b.state)
        #expect(a.verifier != b.verifier)
        #expect((43...128).contains(a.verifier.count), "RFC 7636 length")
        #expect(a.verifier.allSatisfy { $0.isLetter || $0.isNumber || "-._~".contains($0) })
    }

    @Test func callbackMustMatchSchemeAndState() async {
        let sso = SSOSignIn(server: URL(string: "https://abs.test")!)
        for bad in ["cabs://oauth?code=x&state=wrong", "https://evil.test/oauth?code=x&state=\(sso.state)", "cabs://oauth?state=\(sso.state)"] {
            await #expect(throws: CabsError.unexpectedResponse) { try await sso.credentials(from: URL(string: bad)!) }
        }
    }

    @MainActor
    @Test func ssoOnlyServerIsAcceptedWithoutPasswordFields() async {
        let server = StubServer { _ in (200, StubServer.status(authMethods: ["openid"])) }
        let connect = ConnectModel(app: AppModel(store: InMemoryCredentialStore(), storage: .temporary, transport: server.transport))
        connect.address = "abs.test"
        await connect.checkServer()
        #expect(connect.errorMessage == nil)
        #expect(connect.server?.status.allowsSSO == true)
        connect.username = "u"
        connect.password = "p"
        #expect(!connect.canSignIn, "no password sign-in on this server")
    }

    @MainActor
    @Test func unreachableSSOStartIsReported() async {
        let server = StubServer { _ in (200, StubServer.status(authMethods: ["local", "openid"])) }
        let connect = ConnectModel(app: AppModel(store: InMemoryCredentialStore(), storage: .temporary, transport: server.transport))
        connect.address = "abs.invalid"
        await connect.checkServer()
        await connect.signInWithSSO { _ in Issue.record("browser must not open"); throw CancellationError() }
        #expect(connect.errorMessage != nil)
        #expect(!connect.isWorking)
    }
}

extension LiveServerTests {
    /// The whole SSO flow against the dev server started with SSO=1: start at /auth/openid, a
    /// browser stand-in follows the provider and the server back to cabs://oauth, then the code
    /// is traded for tokens that work on the API. Skipped when the server has no SSO.
    @MainActor
    @Test func signsInWithSSO() async throws {
        let status = try await auth.status(of: config.url)
        guard status.allowsSSO else { return }
        #expect(status.ssoButtonTitle == "Sign in with Test SSO")

        let sso = SSOSignIn(server: config.url)
        let providerURL = try await sso.providerURL()
        #expect(providerURL.query()?.contains("code_challenge=\(sso.challenge)") == true)

        let callback = try await Browser().follow(providerURL, until: SSOSignIn.callbackScheme)
        #expect(callback.scheme == "cabs")

        let credentials = try await sso.credentials(from: callback)
        #expect(credentials.username == "ssoreader")
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        try await client.authorize()

        // The pair refreshes like a password sign-in's.
        let refreshed = try await auth.refresh(credentials)
        #expect(refreshed.accessToken != credentials.accessToken)
    }
}

/// Follows redirects one by one (as a browser would) until one points at `scheme`.
private final class Browser: NSObject, URLSessionTaskDelegate {
    func follow(_ url: URL, until scheme: String) async throws -> URL {
        let session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var next = url
        for _ in 0..<10 {
            let (_, response) = try await session.data(from: next)
            guard let location = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"),
                  let target = URL(string: location, relativeTo: next)?.absoluteURL
            else { throw CabsError.unexpectedResponse }
            if target.scheme == scheme { return target }
            next = target
        }
        throw CabsError.unexpectedResponse
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

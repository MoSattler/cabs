import Foundation
import Observation

/// The Connect screen: find the server first, then sign in to it.
@MainActor
@Observable
public final class ConnectModel {
    public struct FoundServer: Equatable {
        public let url: URL
        public let status: ServerStatus
    }

    public var address = "" {
        didSet { if address != oldValue { server = nil } }
    }
    public var username = ""
    public var password = ""

    public private(set) var server: FoundServer?
    public private(set) var isWorking = false
    public var errorMessage: String?

    private let app: AppModel

    public init(app: AppModel, notice: String? = nil) {
        self.app = app
        self.errorMessage = notice
    }

    /// Passwords to an `http://` server travel unencrypted.
    public var isInsecure: Bool { server?.url.scheme == "http" }

    public var canCheckServer: Bool { !isWorking && !address.trimmingCharacters(in: .whitespaces).isEmpty }
    public var canSignIn: Bool {
        !isWorking && server?.status.allowsPasswordLogin == true && !username.isEmpty && !password.isEmpty
    }

    public func checkServer() async {
        guard canCheckServer else { return }
        await run {
            let url = try AuthService.serverURL(from: address)
            let status = try await app.auth.status(of: url)
            guard status.allowsPasswordLogin || status.allowsSSO else { throw CabsError.passwordLoginDisabled }
            server = FoundServer(url: url, status: status)
        }
    }

    public func signIn() async {
        guard canSignIn, let server else { return }
        await run {
            let credentials = try await app.auth.login(server: server.url, username: username, password: password)
            try app.didSignIn(credentials)
            password = ""
        }
    }

    /// `authenticate` shows the provider's page in a browser sheet and returns the URL the
    /// server sent the browser to (`cabs://oauth?…`); it throws CancellationError if dismissed.
    public func signInWithSSO(authenticate: (URL) async throws -> URL) async {
        guard let server, server.status.allowsSSO, !isWorking else { return }
        await run {
            let sso = SSOSignIn(server: server.url)
            let callback = try await authenticate(try await sso.providerURL())
            try app.didSignIn(try await sso.credentials(from: callback))
        }
    }

    private func run(_ work: () async throws -> Void) async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            try await work()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

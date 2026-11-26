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
    public var canSignIn: Bool { !isWorking && server != nil && !username.isEmpty && !password.isEmpty }

    public func checkServer() async {
        guard canCheckServer else { return }
        await run {
            let url = try AuthService.serverURL(from: address)
            let status = try await app.auth.status(of: url)
            guard status.allowsPasswordLogin else { throw CabsError.passwordLoginDisabled }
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

    private func run(_ work: () async throws -> Void) async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            try await work()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

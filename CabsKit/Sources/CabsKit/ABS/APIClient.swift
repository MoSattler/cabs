import Foundation

/// Authenticated calls for one signed-in session.
///
/// Owns the token pair. On a 401 it refreshes once and retries; concurrent 401s share a single
/// refresh because the server rotates the refresh token on every use. If the refresh itself is
/// rejected, the session is over: stored credentials are cleared and `onSessionExpired` runs.
public actor APIClient {
    public nonisolated let id = UUID()
    public nonisolated let serverURL: URL
    public nonisolated let username: String

    private var credentials: Credentials
    private var refreshTask: Task<Credentials, any Error>?
    private let store: any CredentialStore
    private let transport: HTTPTransport
    private let auth: AuthService
    private let onSessionExpired: @Sendable () -> Void

    public init(
        credentials: Credentials,
        store: any CredentialStore,
        transport: @escaping HTTPTransport = URLSession.shared.transport,
        onSessionExpired: @escaping @Sendable () -> Void = {}
    ) {
        self.credentials = credentials
        self.serverURL = credentials.serverURL
        self.username = credentials.username
        self.store = store
        self.transport = transport
        self.auth = AuthService(transport: transport)
        self.onSessionExpired = onSessionExpired
    }

    // MARK: Endpoints

    /// Confirms the session is still valid (refreshing tokens if needed).
    public func authorize() async throws {
        _ = try await send("api/authorize", method: "POST")
    }

    public func libraries() async throws -> [Library] {
        try await send("api/libraries").decode(LibrariesPayload.self).libraries
    }

    /// Ends the session on the server and forgets it on this device.
    public func logout() async {
        refreshTask?.cancel()
        await auth.logout(credentials)
        store.clear()
    }

    // MARK: Plumbing

    func send(_ path: String, method: String = "GET", json body: (any Encodable)? = nil) async throws -> HTTPResponse {
        let token = credentials.accessToken
        var response = try await perform(path, method: method, body: body, token: token)
        if response.status == 401 {
            let fresh = try await refreshed(replacing: token)
            response = try await perform(path, method: method, body: body, token: fresh.accessToken)
            if response.status == 401 {
                expire()
                throw CabsError.sessionExpired
            }
        }
        guard response.isSuccess else { throw CabsError.server(status: response.status) }
        return response
    }

    private func perform(_ path: String, method: String, body: (any Encodable)?, token: String) async throws -> HTTPResponse {
        let request = try URLRequest(
            url: serverURL, path: path, method: method,
            headers: ["Authorization": "Bearer \(token)"],
            json: body
        )
        return try await CabsKit.send(request, using: transport)
    }

    private func refreshed(replacing staleToken: String) async throws -> Credentials {
        // Another request already refreshed while this one was in flight.
        if credentials.accessToken != staleToken { return credentials }
        if let refreshTask { return try await refreshTask.value }

        let current = credentials
        let auth = self.auth
        let task = Task { try await auth.refresh(current) }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let fresh = try await task.value
            credentials = fresh
            // If the keychain write fails, this launch keeps working; the next launch signs in again.
            try? store.save(fresh)
            return fresh
        } catch CabsError.sessionExpired {
            expire()
            throw CabsError.sessionExpired
        }
    }

    private func expire() {
        store.clear()
        onSessionExpired()
    }
}

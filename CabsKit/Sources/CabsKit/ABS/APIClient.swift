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
    public nonisolated let userID: String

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
        self.userID = credentials.userID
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

    /// Newest first. `page` counts from 0.
    public func items(in libraryID: String, page: Int, limit: Int) async throws -> ItemsPage {
        try await send("api/libraries/\(libraryID)/items", query: [
            URLQueryItem(name: "minified", value: "1"),
            URLQueryItem(name: "sort", value: "addedAt"),
            URLQueryItem(name: "desc", value: "1"),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "page", value: String(page)),
        ]).decode(ItemsPage.self)
    }

    /// Books, or podcasts with their in-progress episode, from the library's Continue Listening shelf.
    public func continueListening(in libraryID: String) async throws -> [LibraryItem] {
        let shelves = try await send("api/libraries/\(libraryID)/personalized").decode([Shelf].self)
        return shelves.first { $0.id == "continue-listening" }?.items ?? []
    }

    /// One item with its chapters (books) or episodes (podcasts).
    public func item(_ id: String) async throws -> LibraryItem {
        try await send("api/items/\(id)", query: [URLQueryItem(name: "expanded", value: "1")]).decode(LibraryItem.self)
    }

    /// All of the signed-in user's progress, keyed by book or episode.
    public func mediaProgress() async throws -> [ProgressKey: MediaProgress] {
        let progress = try await send("api/me").decode(MePayload.self).mediaProgress
        return Dictionary(progress.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Cover image bytes, or nil when the item has none. Served from the URL cache when possible:
    /// the URL carries `updatedAt`, so a changed cover gets a new cache entry.
    public func cover(of item: LibraryItem, width: Int) async throws -> Data? {
        guard item.hasCover else { return nil }
        do {
            return try await send("api/items/\(item.id)/cover", query: [
                URLQueryItem(name: "width", value: String(width)),
                URLQueryItem(name: "ts", value: String(Int(item.updatedAt))),
            ], cachePolicy: .returnCacheDataElseLoad).data
        } catch CabsError.server(status: 404) {
            return nil
        }
    }

    /// Ends the session on the server and forgets it on this device.
    public func logout() async {
        refreshTask?.cancel()
        await auth.logout(credentials)
        store.clear()
    }

    /// A GET request for `path` with a token good for at least five more minutes, for work
    /// that runs outside this client (file downloads).
    public func authorizedRequest(_ path: String) async throws -> URLRequest {
        var token = credentials.accessToken
        if let expiry = Self.expiry(of: token), expiry.timeIntervalSinceNow < 300 {
            token = try await refreshed(replacing: token).accessToken
        }
        var request = try URLRequest(url: serverURL, path: path, method: "GET")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// The `exp` claim of a JWT, or nil if it has none.
    static func expiry(of token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        struct Claims: Decodable { let exp: Double? }
        guard let data = Data(base64Encoded: payload), let exp = (try? JSONDecoder().decode(Claims.self, from: data))?.exp else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    // MARK: Plumbing

    func send(
        _ path: String, method: String = "GET", query: [URLQueryItem] = [], json body: (any Encodable)? = nil,
        cachePolicy: URLRequest.CachePolicy = .useProtocolCachePolicy
    ) async throws -> HTTPResponse {
        func perform(token: String) async throws -> HTTPResponse {
            var request = try URLRequest(
                url: serverURL, path: path, method: method, query: query,
                headers: ["Authorization": "Bearer \(token)"],
                json: body
            )
            request.cachePolicy = cachePolicy
            return try await CabsKit.send(request, using: transport)
        }

        let token = credentials.accessToken
        var response = try await perform(token: token)
        if response.status == 401 {
            let fresh = try await refreshed(replacing: token)
            response = try await perform(token: fresh.accessToken)
            if response.status == 401 {
                expire()
                throw CabsError.sessionExpired
            }
        }
        guard response.isSuccess else { throw CabsError.server(status: response.status) }
        return response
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

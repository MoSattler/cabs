import Foundation
import os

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

    /// Every book or podcast of a library, without chapters or episodes. `limit=0` is the
    /// documented way to ask for all of them.
    public func allItems(in libraryID: String) async throws -> [LibraryItem] {
        try await send("api/libraries/\(libraryID)/items", query: [
            URLQueryItem(name: "minified", value: "1"),
            URLQueryItem(name: "limit", value: "0"),
        ]).decode(ItemsPage.self).results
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

    /// What the server has for a `ProgressKey`.
    enum Found: Equatable, Sendable {
        case book(LibraryItem)
        case episode(Episode)
        /// It was removed there.
        case nothing
    }

    /// The book or episode as it is on the server now, with its chapters ("Get a Library Item",
    /// "Get a Podcast Episode"). The server answers with a 404 once it was removed there.
    func find(_ key: ProgressKey) async throws -> Found {
        do {
            guard let episodeID = key.episodeID else { return .book(try await item(key.itemID)) }
            return .episode(try await send("api/podcasts/\(key.itemID)/episode/\(episodeID)").decode(Episode.self))
        } catch CabsError.server(status: 404, _) {
            return .nothing
        }
    }

    /// All of the signed-in user's progress, keyed by book or episode.
    public func mediaProgress() async throws -> [ProgressKey: MediaProgress] {
        let progress = try await send("api/me").decode(MePayload.self).mediaProgress
        return Dictionary(progress.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Books and episodes started and not finished, most recently listened first ("Get Library
    /// Items In Progress"). An episode comes as its podcast with `recentEpisode` set. The server
    /// also lists what was removed from Continue Listening; `MediaProgress.isInProgress` tells.
    public func itemsInProgress(limit: Int) async throws -> [LibraryItem] {
        struct Payload: Decodable { let libraryItems: [LibraryItem] }
        return try await send("api/me/items-in-progress", query: [URLQueryItem(name: "limit", value: String(limit))]).decode(Payload.self).libraryItems
    }

    /// The signed-in user's progress on one book or episode, nil if it was never started ("Get a
    /// Media Progress").
    public func mediaProgress(of key: ProgressKey) async throws -> MediaProgress? {
        do {
            return try await send(progressPath(key)).decode(MediaProgress.self)
        } catch CabsError.server(status: 404, _) {
            return nil
        }
    }

    /// Marks a book or an episode as finished ("Create/Update Media Progress").
    public func markFinished(_ key: ProgressKey) async throws {
        struct Body: Encodable { let isFinished = true }
        _ = try await send(progressPath(key), method: "PATCH", json: Body())
    }

    /// Puts a book or an episode that was put away back in progress. The server puts one heard to
    /// the end back at its start; the other keeps its position. Anything else is left as it is
    /// ("Create/Update Media Progress").
    public func reopen(_ key: ProgressKey) async throws {
        struct Body: Encodable { let isFinished = false, hideFromContinueListening = false }
        guard try await mediaProgress(of: key)?.isPutAway == true else { return }
        _ = try await send(progressPath(key), method: "PATCH", json: Body())
    }

    private func progressPath(_ key: ProgressKey) -> String {
        ["api/me/progress", key.itemID, key.episodeID].compactMap(\.self).joined(separator: "/")
    }

    /// "Remove an Item From Continue Listening": the server stops counting it as in progress
    /// until it is listened to again. The position is kept.
    public func removeFromContinueListening(progressID: String) async throws {
        _ = try await send("api/me/progress/\(progressID)/remove-from-continue-listening")
    }

    /// Cover image bytes at `width` pixels, or nil when the item has none.
    public func cover(of item: LibraryItem, width: Int) async throws -> Data? {
        guard item.hasCover else { return nil }
        do {
            return try await send("api/items/\(item.id)/cover", query: [URLQueryItem(name: "width", value: String(width))]).data
        } catch CabsError.server(status: 404, _) {
            return nil
        }
    }

    /// A stretch of one of an item's files ("Download a Library Item's File", with an HTTP
    /// `Range`): enough to read what the file says about itself without fetching all of it.
    /// A server that ignores the range answers with the whole file.
    func fileBytes(_ bytes: Range<Int>, ofFile ino: String, in itemID: String, onWiFiOnly: Bool = false) async throws -> Data {
        try await send(
            "api/items/\(itemID)/file/\(ino)/download",
            headers: ["Range": "bytes=\(bytes.lowerBound)-\(bytes.upperBound - 1)"], onWiFiOnly: onWiFiOnly
        ).data
    }

    /// Whether the server lets this account download files (`permissions.download`).
    public func canDownload() async throws -> Bool {
        struct Payload: Decodable {
            struct User: Decodable {
                struct Permissions: Decodable { let download: Bool }
                let permissions: Permissions
            }
            let user: User
        }
        return try await send("api/authorize", method: "POST").decode(Payload.self).user.permissions.download
    }

    /// What the server lets this account do. What it would refuse isn't offered.
    struct Abilities: Codable, Equatable {
        /// Admins only: adding a podcast, reading its feed, checking it and fetching episodes.
        var isAdmin = false
        /// Changing what the server does for a podcast (`permissions.update`).
        var canUpdate = false
        /// Removing a book or a podcast (`permissions.delete`).
        var canDelete = false
    }

    func abilities() async throws -> Abilities {
        struct Payload: Decodable {
            struct User: Decodable {
                struct Permissions: Decodable { let update, delete: Bool }
                let type: String
                let permissions: Permissions
            }
            let user: User
        }
        let user = try await send("api/authorize", method: "POST").decode(Payload.self).user
        return Abilities(isAdmin: user.type == "root" || user.type == "admin", canUpdate: user.permissions.update, canDelete: user.permissions.delete)
    }

    /// Takes a book or a podcast off the server ("Delete a Library Item"). Its files stay on the
    /// server's disk, where a later library scan finds them again, unless `deletingFiles`.
    func removeItem(_ id: String, deletingFiles: Bool) async throws {
        _ = try await send("api/items/\(id)", method: "DELETE", query: deletingFiles ? [URLQueryItem(name: "hard", value: "1")] : [])
    }

    /// Ends the session on the server and forgets it on this device.
    public func logout() async {
        refreshTask?.cancel()
        await auth.logout(credentials)
        store.clear()
    }

    /// A GET request for `path` carrying the current access token, for transfers that run
    /// outside this client (file downloads). If the server answers 401, call `authorize()`,
    /// which renews the token, and ask again.
    public func authorizedRequest(_ path: String) throws -> URLRequest {
        try URLRequest(url: serverURL, path: path, method: "GET", headers: ["Authorization": "Bearer \(credentials.accessToken)"])
    }

    // MARK: Plumbing

    /// `onWiFiOnly` keeps a request off mobile data, personal hotspots and Low Data Mode: it
    /// then fails at once, with nothing sent.
    func send(_ path: String, method: String = "GET", query: [URLQueryItem] = [], headers: [String: String] = [:], onWiFiOnly: Bool = false, json body: (any Encodable)? = nil) async throws -> HTTPResponse {
        func perform(token: String) async throws -> HTTPResponse {
            var request = try URLRequest(
                url: serverURL, path: path, method: method, query: query,
                headers: headers.merging(["Authorization": "Bearer \(token)"]) { _, own in own },
                json: body
            )
            if onWiFiOnly {
                request.allowsExpensiveNetworkAccess = false
                request.allowsConstrainedNetworkAccess = false
            }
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
        guard response.isSuccess else { throw CabsError.server(status: response.status, reason: response.reason) }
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
            Logger.network.notice("Access token renewed")
            // If the keychain write fails, this launch keeps working; the next launch signs in again.
            try? store.save(fresh)
            return fresh
        } catch CabsError.sessionExpired {
            expire()
            throw CabsError.sessionExpired
        }
    }

    private func expire() {
        Logger.network.error("Session expired: signed out")
        store.clear()
        onSessionExpired()
    }
}

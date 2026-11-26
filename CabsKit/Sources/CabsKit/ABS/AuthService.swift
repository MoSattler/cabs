import Foundation

/// Unauthenticated and token-management calls: finding a server, signing in, refreshing, signing out.
///
/// Audiobookshelf (2.26+) issues a short-lived access token and a rotating refresh token.
/// Mobile clients ask for the refresh token in the body with `x-return-tokens: true`
/// and send it back in `x-refresh-token`.
public struct AuthService: Sendable {
    public static let minimumServerVersion = "2.26.0"

    private let transport: HTTPTransport

    public init(transport: @escaping HTTPTransport = URLSession.shared.transport) {
        self.transport = transport
    }

    /// Turns what someone typed into a server base URL: adds `https://` when no scheme is given,
    /// keeps a reverse-proxy subpath such as `/audiobookshelf`, drops a trailing slash.
    public static func serverURL(from input: String) throws -> URL {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") {
            text = "https://" + text
        }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty
        else { throw CabsError.invalidAddress }
        components.scheme = scheme
        components.query = nil
        components.fragment = nil
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        guard let url = components.url else { throw CabsError.invalidAddress }
        return url
    }

    public func status(of server: URL) async throws -> ServerStatus {
        let response = try await send(URLRequest(url: server, path: "status", method: "GET"), using: transport)
        guard response.isSuccess,
              let status = try? response.decode(ServerStatus.self),
              status.app == "audiobookshelf"
        else { throw CabsError.notAudiobookshelf }
        guard status.isInit else { throw CabsError.serverNotSetUp }
        guard Self.isSupported(version: status.serverVersion) else {
            throw CabsError.serverTooOld(version: status.serverVersion)
        }
        return status
    }

    public func login(server: URL, username: String, password: String) async throws -> Credentials {
        struct Body: Encodable { let username: String; let password: String }
        let request = try URLRequest(
            url: server, path: "login", method: "POST",
            headers: ["x-return-tokens": "true"],
            json: Body(username: username, password: password)
        )
        let response = try await send(request, using: transport)
        switch response.status {
        case 200..<300: return try credentials(from: response, server: server)
        case 401: throw CabsError.invalidCredentials
        case 429: throw CabsError.tooManyAttempts
        default: throw CabsError.server(status: response.status)
        }
    }

    /// Exchanges the refresh token for a new pair. The old refresh token stops working (after a short grace period).
    func refresh(_ current: Credentials) async throws -> Credentials {
        let request = try URLRequest(
            url: current.serverURL, path: "auth/refresh", method: "POST",
            headers: ["x-refresh-token": current.refreshToken]
        )
        let response = try await send(request, using: transport)
        switch response.status {
        case 200..<300: return try credentials(from: response, server: current.serverURL)
        case 401, 403: throw CabsError.sessionExpired
        default: throw CabsError.server(status: response.status)
        }
    }

    /// Ends this device's session on the server. Best effort: signing out locally must not depend on the network.
    func logout(_ current: Credentials) async {
        guard let request = try? URLRequest(
            url: current.serverURL, path: "logout", method: "POST",
            headers: ["x-refresh-token": current.refreshToken]
        ) else { return }
        _ = try? await send(request, using: transport)
    }

    private func credentials(from response: HTTPResponse, server: URL) throws -> Credentials {
        let user = try response.decode(UserPayload.self).user
        guard let access = user.accessToken, let refresh = user.refreshToken else { throw CabsError.unexpectedResponse }
        return Credentials(serverURL: server, userID: user.id, username: user.username, accessToken: access, refreshToken: refresh)
    }

    static func isSupported(version: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let have = parts(version), need = parts(minimumServerVersion)
        for i in 0..<need.count {
            let h = i < have.count ? have[i] : 0
            if h != need[i] { return h > need[i] }
        }
        return true
    }
}

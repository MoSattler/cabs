import Foundation

/// What a signed-in device keeps: where the server is, who is signed in, and the token pair.
public struct Credentials: Codable, Sendable, Equatable {
    public var serverURL: URL
    public var userID: String
    public var username: String
    public var accessToken: String
    public var refreshToken: String

    public init(serverURL: URL, userID: String, username: String, accessToken: String, refreshToken: String) {
        self.serverURL = serverURL
        self.userID = userID
        self.username = username
        self.accessToken = accessToken
        self.refreshToken = refreshToken
    }
}

/// `GET /status`: answered without signing in.
public struct ServerStatus: Decodable, Sendable, Equatable {
    public let app: String
    public let serverVersion: String
    public let isInit: Bool
    public let authMethods: [String]
    public let authFormData: AuthFormData?

    public struct AuthFormData: Decodable, Sendable, Equatable {
        public let authOpenIDButtonText: String?
    }

    public var allowsPasswordLogin: Bool { authMethods.contains("local") }
    public var allowsSSO: Bool { authMethods.contains("openid") }
    public var ssoButtonTitle: String { authFormData?.authOpenIDButtonText.flatMap(\.nonEmpty) ?? "Sign in with SSO" }
}

public struct Library: Decodable, Sendable, Equatable, Identifiable {
    public enum MediaType: String, Codable, Sendable {
        case book
        case podcast
    }

    /// Where a library keeps its files on the server.
    public struct Folder: Decodable, Sendable, Equatable {
        public let id: String
        public let fullPath: String
    }

    public let id: String
    public let name: String
    public let mediaType: MediaType
    public let folders: [Folder]?
}

/// The part of the login, refresh and authorize payloads Cabs reads.
struct UserPayload: Decodable {
    struct User: Decodable {
        let id: String
        let username: String
        let accessToken: String?
        let refreshToken: String?
    }

    let user: User
}

struct LibrariesPayload: Decodable {
    let libraries: [Library]
}

import Foundation
@testable import CabsKit

/// A fake Audiobookshelf server: answers requests from a handler and records them.
final class StubServer: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) async throws -> (Int, Data)

    let baseURL = URL(string: "https://abs.test")!
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let handler: Handler

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    func requests(to path: String) -> [URLRequest] {
        requests.filter { $0.url?.path() == path }
    }

    var transport: HTTPTransport {
        { [self] request in
            lock.withLock { recorded.append(request) }
            let (status, data) = try await handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (data, response)
        }
    }

    func credentials(access: String = "access-1", refresh: String = "refresh-1") -> Credentials {
        Credentials(serverURL: baseURL, userID: "u1", username: "reader", accessToken: access, refreshToken: refresh)
    }

    static func json(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    static func userPayload(access: String, refresh: String?) -> Data {
        var user: [String: Any] = ["id": "u1", "username": "reader", "accessToken": access]
        user["refreshToken"] = refresh
        return json(["user": user, "userDefaultLibraryId": "lib1"])
    }

    static func status(version: String = "2.38.0", isInit: Bool = true, authMethods: [String] = ["local"]) -> Data {
        json(["app": "audiobookshelf", "serverVersion": version, "isInit": isInit, "language": "en-us", "authMethods": authMethods])
    }

    static let libraries = json([
        "libraries": [
            ["id": "lib1", "name": "Audiobooks", "mediaType": "book", "folders": []],
            ["id": "lib2", "name": "Podcasts", "mediaType": "podcast", "folders": []],
        ],
    ])
}

extension URLRequest {
    var bearer: String? {
        value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
    }

    var jsonBody: [String: Any]? {
        httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

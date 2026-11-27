import CryptoKit
import Foundation

/// Single sign-on through the server's OpenID Connect setup, the way Audiobookshelf expects
/// mobile apps to do it:
///
/// 1. The app asks `/auth/openid` (PKCE challenge, `redirect_uri=cabs://oauth`) for the
///    provider's sign-in page, without following the redirect. That request also starts a
///    server-side sign-in session, kept in this object's own cookie jar.
/// 2. A browser sheet shows the provider's page. When it's done, the server sends the browser
///    to `cabs://oauth?code=…&state=…`.
/// 3. The app trades the code (with the PKCE verifier, same cookie jar) at
///    `/auth/openid/callback` for the usual access and refresh tokens.
///
/// The server admin must allow `cabs://oauth` under Settings › Authentication ›
/// Allowed Mobile Redirect URIs.
public final class SSOSignIn: Sendable {
    public static let callbackScheme = "cabs"
    static let redirectURI = "cabs://oauth"

    let server: URL
    let state: String
    let verifier: String
    private let session: URLSession

    public init(server: URL) {
        self.server = server
        state = Self.randomToken()
        verifier = Self.randomToken() + Self.randomToken()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    var challenge: String { Self.challenge(for: verifier) }

    /// PKCE S256: base64url(SHA-256(verifier)), no padding.
    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    /// Step 1: the provider's sign-in page to show in the browser sheet.
    public func providerURL() async throws -> URL {
        let request = try URLRequest(url: server, path: "auth/openid", method: "GET", query: [
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "client_id", value: "Cabs"),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "state", value: state),
        ])
        let (body, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CabsError.unexpectedResponse }
        switch http.statusCode {
        case 300..<400:
            // "It will include your generated state-parameter, check if it matches."
            guard let location = http.value(forHTTPHeaderField: "Location"), let url = URL(string: location, relativeTo: server)?.absoluteURL,
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "state" })?.value == state
            else { throw CabsError.unexpectedResponse }
            return url
        case 400:
            // "You submitted an invalid parameter": the server says which in the body.
            throw CabsError.ssoRefused(reason: String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            throw CabsError.server(status: http.statusCode)
        }
    }

    /// Step 3: trades the browser's `cabs://oauth?code=…&state=…` for credentials.
    public func credentials(from callback: URL) async throws -> Credentials {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard callback.scheme == Self.callbackScheme,
              items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value
        else { throw CabsError.unexpectedResponse }

        var request = try URLRequest(url: server, path: "auth/openid/callback", method: "GET", query: [
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: verifier),
        ])
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (body, response) = try await data(for: request)
        guard let http = response as? HTTPURLResponse else { throw CabsError.unexpectedResponse }
        switch http.statusCode {
        case 200..<300:
            let user = try HTTPResponse(status: http.statusCode, data: body).decode(UserPayload.self).user
            guard let access = user.accessToken, let refresh = user.refreshToken else { throw CabsError.unexpectedResponse }
            return Credentials(serverURL: server, userID: user.id, username: user.username, accessToken: access, refreshToken: refresh)
        case 401: throw CabsError.invalidCredentials
        default: throw CabsError.server(status: http.statusCode)
        }
    }

    private func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch let error as URLError {
            throw CabsError.network(error.localizedDescription)
        }
    }

    private static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        return base64URL(Data(bytes))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Step 1 needs the redirect itself, not the provider's page.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

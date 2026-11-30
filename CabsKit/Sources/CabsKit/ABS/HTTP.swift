import Foundation
import os

/// Sends one HTTP request. Production code uses `URLSession.transport`; tests pass a fake.
public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

extension URLSession {
    public var transport: HTTPTransport {
        { request in try await self.data(for: request) }
    }
}

/// A response with its status code, after transport errors have become `CabsError.network`.
struct HTTPResponse {
    let status: Int
    let data: Data

    var isSuccess: Bool { (200..<300).contains(status) }

    /// What the server said about a refusal: Audiobookshelf answers many with a line of plain
    /// text ("Podcast already exists"). Nil for an empty body, a page or a document.
    var reason: String? {
        guard let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.count <= 200, !text.contains("\n"), let first = text.first, !"<{[".contains(first)
        else { return nil }
        return text
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw CabsError.unexpectedResponse
        }
    }
}

extension URLRequest {
    init(
        url base: URL, path: String, method: String, query: [URLQueryItem] = [],
        headers: [String: String] = [:], json body: (any Encodable)? = nil
    ) throws {
        let url = base.appending(path: path)
        self.init(url: query.isEmpty ? url : url.appending(queryItems: query))
        httpMethod = method
        timeoutInterval = 30
        for (name, value) in headers {
            setValue(value, forHTTPHeaderField: name)
        }
        if let body {
            setValue("application/json", forHTTPHeaderField: "Content-Type")
            httpBody = try JSONEncoder().encode(body)
        }
    }
}

/// Every request to the server goes through here, and each one is logged: method, path (no
/// address, no query) and what came back.
func send(_ request: URLRequest, using transport: HTTPTransport) async throws -> HTTPResponse {
    let method = request.httpMethod ?? "GET", path = loggedPath(of: request.url)
    let started = ContinuousClock.now
    let data: Data
    let response: URLResponse
    do {
        (data, response) = try await transport(request)
    } catch let error as URLError {
        Logger.network.error("\(method, privacy: .public) \(path, privacy: .public) failed: \(error.logDescription, privacy: .public)")
        throw CabsError.network(error.localizedDescription)
    }
    guard let http = response as? HTTPURLResponse else { throw CabsError.unexpectedResponse }
    let milliseconds = (ContinuousClock.now - started) / .milliseconds(1)
    let result = HTTPResponse(status: http.statusCode, data: data)
    if result.isSuccess {
        Logger.network.info("\(method, privacy: .public) \(path, privacy: .public) \(result.status) in \(Int(milliseconds)) ms")
    } else {
        Logger.network.notice("\(method, privacy: .public) \(path, privacy: .public) \(result.status) in \(Int(milliseconds)) ms\(result.reason.map { ": \($0)" } ?? "", privacy: .public)")
    }
    return result
}

/// The request's path for the log, with any playback session's id left out: until the session
/// is closed, its id is all it takes to fetch its audio (`/public/session/:id/track/:index`).
func loggedPath(of url: URL?) -> String {
    var parts = (url?.path() ?? "").split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    for index in parts.indices.dropFirst() where parts[index - 1] == "session" {
        parts[index] = "…"
    }
    return parts.joined(separator: "/")
}

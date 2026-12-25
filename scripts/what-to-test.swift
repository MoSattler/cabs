// Fills in TestFlight's What to Test for a build release.yml uploaded, with that version's notes from CHANGELOG.md,
// through the App Store Connect API (https://developer.apple.com/documentation/appstoreconnectapi).
//   swift scripts/what-to-test.swift <the uploaded Cabs.app> CHANGELOG.md
// The API key comes from ASC_KEY (the .p8 file's text), ASC_KEY_ID and ASC_ISSUER_ID, as in release.yml.
import CryptoKit
import Foundation

// Line by line, so the job's log shows the wait as it happens.
setvbuf(stdout, nil, _IOLBF, 0)

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// That version's section of CHANGELOG.md as plain text, since TestFlight shows Markdown as it is:
/// release-please's headings and bullets, without the commit links.
func releaseNotes(for version: String, in changelog: String) throws -> String {
    var lines: [String] = []
    var inSection = false
    for line in changelog.split(separator: "\n", omittingEmptySubsequences: false) {
        if line.hasPrefix("## ") {
            if inSection { break }
            inSection = line.hasPrefix("## [\(version)]")
        } else if !inSection || line.allSatisfy(\.isWhitespace) {
            continue
        } else if line.hasPrefix("### ") {
            lines += (lines.isEmpty ? [] : [""]) + [String(line.dropFirst(4))]
        } else if line.hasPrefix("* ") {
            lines.append("• " + withoutCommitLink(line.dropFirst(2)))
        } else {
            lines.append(String(line))
        }
    }
    guard !lines.isEmpty else { throw Failure("CHANGELOG.md has no notes for \(version)") }
    return lines.joined(separator: "\n")
}

/// "Fixes it ([a6d8344](https://github.com/…))" → "Fixes it"
func withoutCommitLink(_ text: Substring) -> String {
    guard text.hasSuffix("))"), let link = text.range(of: " ([", options: .backwards) else { return String(text) }
    return String(text[..<link.lowerBound])
}

/// The App Store Connect API with a team key, as "Generating tokens for API requests" describes.
struct AppStoreConnect {
    let key: P256.Signing.PrivateKey
    let keyID: String
    let issuerID: String

    /// Each request gets a new token, good for ten minutes (App Store Connect takes at most 20).
    func token() throws -> String {
        let now = Int(Date().timeIntervalSince1970)
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID, "typ": "JWT"])
        let claims = try JSONSerialization.data(withJSONObject: [
            "iss": issuerID, "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1",
        ])
        let signed = header.base64URL + "." + claims.base64URL
        return signed + "." + (try key.signature(for: Data(signed.utf8))).rawRepresentation.base64URL
    }

    /// The response's body, or a failure with what App Store Connect said.
    @discardableResult
    func send(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil) async throws -> Data {
        var url = URLComponents(string: "https://api.appstoreconnect.apple.com" + path)!
        if !query.isEmpty { url.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: url.url!)
        request.httpMethod = method
        request.setValue("Bearer \(try token())", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw Failure("\(method) \(path) answered \(status): \(String(decoding: data, as: UTF8.self))")
        }
        return data
    }

    /// The IDs of the resources a GET lists.
    func ids(_ path: String, _ query: [String: String] = [:]) async throws -> [String] {
        struct Page: Decodable {
            struct Resource: Decodable { let id: String }
            let data: [Resource]
        }
        return try JSONDecoder().decode(Page.self, from: await send("GET", path, query: query)).data.map(\.id)
    }
}

extension Data {
    /// Base64url without padding, as JSON Web Tokens use.
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

do {
    let arguments = CommandLine.arguments
    guard arguments.count == 3 else { throw Failure("Usage: swift scripts/what-to-test.swift <Cabs.app> CHANGELOG.md") }
    guard let info = Bundle(path: arguments[1])?.infoDictionary, let bundleID = info["CFBundleIdentifier"] as? String,
          let version = info["CFBundleShortVersionString"] as? String, let build = info["CFBundleVersion"] as? String
    else { throw Failure("\(arguments[1]) has no bundle ID, version or build") }
    // The iPhone and Mac builds of a version can have the same number.
    let platforms = info["CFBundleSupportedPlatforms"] as? [String] ?? []
    let platform = platforms.contains("MacOSX") ? "MAC_OS" : "IOS"
    let notes = try releaseNotes(for: version, in: String(contentsOfFile: arguments[2], encoding: .utf8))
    print("What to Test for \(version) (\(build), \(platform)):\n\(notes)\n")

    let environment = ProcessInfo.processInfo.environment
    guard let pem = environment["ASC_KEY"], let keyID = environment["ASC_KEY_ID"], let issuerID = environment["ASC_ISSUER_ID"]
    else { throw Failure("Set ASC_KEY, ASC_KEY_ID and ASC_ISSUER_ID") }
    let api = AppStoreConnect(key: try P256.Signing.PrivateKey(pemRepresentation: pem), keyID: keyID, issuerID: issuerID)

    guard let app = try await api.ids("/v1/apps", ["filter[bundleId]": bundleID]).first
    else { throw Failure("App Store Connect has no app \(bundleID)") }
    // App Store Connect lists the build once it starts processing it.
    var buildID: String?
    for _ in 1...40 {
        buildID = try await api.ids("/v1/builds", [
            "filter[app]": app, "filter[preReleaseVersion.version]": version, "filter[version]": build,
            "filter[preReleaseVersion.platform]": platform,
        ]).first
        if buildID != nil { break }
        print("Waiting for App Store Connect to list \(version) (\(build))…")
        try await Task.sleep(for: .seconds(30))
    }
    guard let buildID else { throw Failure("App Store Connect didn't list \(version) (\(build)) within 20 minutes") }

    // The notes are in English: they go in each language the build already has, or in a new en-US one.
    let localizations = try await api.ids("/v1/builds/\(buildID)/betaBuildLocalizations")
    for localization in localizations {
        try await api.send("PATCH", "/v1/betaBuildLocalizations/\(localization)", body: [
            "data": ["type": "betaBuildLocalizations", "id": localization, "attributes": ["whatsNew": notes]],
        ])
    }
    if localizations.isEmpty {
        try await api.send("POST", "/v1/betaBuildLocalizations", body: [
            "data": [
                "type": "betaBuildLocalizations",
                "attributes": ["locale": "en-US", "whatsNew": notes],
                "relationships": ["build": ["data": ["type": "builds", "id": buildID]]],
            ],
        ])
    }
    print("TestFlight shows these notes with \(version) (\(build)).")
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}

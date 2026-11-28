// Submits a release of Cabs for App Review through the App Store Connect API
// (https://developer.apple.com/documentation/appstoreconnectapi), once its build is uploaded.
// .github/workflows/release.yml runs it after each release:
//
//   ASC_KEY_PATH=AuthKey.p8 ASC_KEY_ID=… ASC_ISSUER_ID=… VERSION=1.2.0 RELEASE_NOTES="$(…)" swift scripts/submit-for-review.swift
//
// It waits for the newest build of VERSION to be processed, makes VERSION the app's editable App Store version
// with that build, sets the release notes as What's New in every language and submits it for review, to be
// released as soon as Apple approves it.

import CryptoKit
import Foundation

typealias JSON = [String: Any]

let bundleID = "com.mosattler.cabs"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func environment(_ name: String) -> String {
    guard let value = ProcessInfo.processInfo.environment[name], !value.isEmpty else { fail("\(name) is not set") }
    return value
}

/// The changelog entry release-please wrote, as plain text for the App Store: its headings and bullets,
/// without Markdown, links or commit hashes.
func appStoreText(fromChangelog markdown: String) -> String {
    var lines: [String] = []
    for rawLine in markdown.components(separatedBy: .newlines) {
        var line = rawLine.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("## ") { continue } // "## [1.2.0](compare link) (date)"
        if line.hasPrefix("### ") { line.removeFirst(4) } // "### Features"
        if line.hasPrefix("* ") { line = "• " + line.dropFirst(2) }
        line = line.replacing(#/ \(\[[0-9a-f]{7,40}\]\([^)]*\)\)/#, with: "") // " ([96effec](commit link))"
        line = line.replacing(#/\[([^\]]*)\]\([^)]*\)/#) { String($0.output.1) } // other links keep their text
        line = line.replacing("**", with: "")
        if line.isEmpty, lines.last?.isEmpty ?? true { continue }
        lines.append(line)
    }
    return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
}

struct AppStoreConnect {
    let keyID: String
    let issuerID: String
    let key: P256.Signing.PrivateKey

    /// A token for one request. Apple accepts tokens that expire at most 20 minutes after they're made.
    func token() throws -> String {
        func base64URL(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let now = Int(Date().timeIntervalSince1970)
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID, "typ": "JWT"])
        let payload = try JSONSerialization.data(withJSONObject: [
            "iss": issuerID, "iat": now, "exp": now + 10 * 60, "aud": "appstoreconnect-v1",
        ])
        let signed = base64URL(header) + "." + base64URL(payload)
        return signed + "." + base64URL(try key.signature(for: Data(signed.utf8)).rawRepresentation)
    }

    @discardableResult
    func call(_ method: String, _ path: String, query: [String: String] = [:], body: JSON? = nil) async throws -> JSON {
        var components = URLComponents(string: "https://api.appstoreconnect.apple.com" + path)!
        if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(try token())", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? JSON ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let errors = (json["errors"] as? [JSON] ?? []).map { "\($0["title"] ?? "") \($0["detail"] ?? "")" }
            fail("\(method) \(path) answered \(status). \(errors.joined(separator: " "))")
        }
        return json
    }

    func list(_ path: String, query: [String: String] = [:]) async throws -> [JSON] {
        try await call("GET", path, query: query)["data"] as? [JSON] ?? []
    }
}

func id(_ resource: JSON?) -> String? { resource?["id"] as? String }
func attribute(_ name: String, of resource: JSON) -> Any? { (resource["attributes"] as? JSON)?[name] }

let api = try AppStoreConnect(
    keyID: environment("ASC_KEY_ID"),
    issuerID: environment("ASC_ISSUER_ID"),
    key: P256.Signing.PrivateKey(pemRepresentation: String(contentsOfFile: environment("ASC_KEY_PATH"), encoding: .utf8))
)
let version = environment("VERSION")
let whatsNew = appStoreText(fromChangelog: environment("RELEASE_NOTES"))

guard let appID = id(try await api.list("/v1/apps", query: ["filter[bundleId]": bundleID]).first) else {
    fail("App Store Connect has no app with the bundle ID \(bundleID)")
}

// The build xcodebuild just uploaded: the newest one of this version. Processing usually takes minutes.
var buildID: String?
let deadline = Date().addingTimeInterval(60 * 60)
while buildID == nil {
    let build = try await api.list("/v1/builds", query: [
        "filter[app]": appID,
        "filter[preReleaseVersion.version]": version,
        "filter[preReleaseVersion.platform]": "IOS",
        "sort": "-uploadedDate",
        "limit": "1",
    ]).first
    switch build.flatMap({ attribute("processingState", of: $0) as? String }) {
    case "VALID": buildID = id(build)
    case let state? where state != "PROCESSING": fail("App Store Connect says build \(id(build) ?? "") of \(version) is \(state)")
    default:
        guard Date() < deadline else { fail("the build of \(version) still wasn't processed after an hour") }
        print("Waiting for App Store Connect to process the build of \(version)…")
        try await Task.sleep(for: .seconds(30))
    }
}
print("Build \(buildID!) of \(version) is processed.")

// App Store Connect keeps one editable version at a time. If there is one (made by hand, left by a run that
// stopped, or rejected), it becomes this version; otherwise this version is made.
let versionChanges: JSON = [
    "attributes": ["versionString": version, "releaseType": "AFTER_APPROVAL"],
    "relationships": ["build": ["data": ["type": "builds", "id": buildID!]]],
]
let editable = try await api.list("/v1/apps/\(appID)/appStoreVersions", query: [
    "filter[platform]": "IOS",
    "filter[appVersionState]": "PREPARE_FOR_SUBMISSION,DEVELOPER_REJECTED,REJECTED,METADATA_REJECTED,INVALID_BINARY",
]).first
let versionID: String
if let existing = id(editable) {
    versionID = existing
    try await api.call("PATCH", "/v1/appStoreVersions/\(versionID)", body: [
        "data": versionChanges.merging(["type": "appStoreVersions", "id": versionID]) { $1 },
    ])
} else {
    let created = try await api.call("POST", "/v1/appStoreVersions", body: [
        "data": [
            "type": "appStoreVersions",
            "attributes": ["platform": "IOS", "versionString": version, "releaseType": "AFTER_APPROVAL"],
            "relationships": [
                "app": ["data": ["type": "apps", "id": appID]],
                "build": ["data": ["type": "builds", "id": buildID!]],
            ],
        ] as JSON,
    ])
    guard let createdID = id(created["data"] as? JSON) else { fail("App Store Connect returned no ID for version \(version)") }
    versionID = createdID
}
print("App Store version \(version) has build \(buildID!).")

for localization in try await api.list("/v1/appStoreVersions/\(versionID)/appStoreVersionLocalizations") {
    guard let localizationID = id(localization) else { continue }
    try await api.call("PATCH", "/v1/appStoreVersionLocalizations/\(localizationID)", body: [
        "data": ["type": "appStoreVersionLocalizations", "id": localizationID, "attributes": ["whatsNew": whatsNew]] as JSON,
    ])
    print("What's New set for \(attribute("locale", of: localization) ?? localizationID).")
}

// A submission that isn't sent yet, or one Apple sent back, is reused, as App Store Connect does when resubmitting.
let open = try await api.call("GET", "/v1/reviewSubmissions", query: [
    "filter[app]": appID,
    "filter[platform]": "IOS",
    "filter[state]": "READY_FOR_REVIEW,UNRESOLVED_ISSUES",
    "include": "appStoreVersionForReview",
])
let reused = (open["data"] as? [JSON])?.first
let submissionID: String
if let reusedID = id(reused) {
    submissionID = reusedID
} else {
    let created = try await api.call("POST", "/v1/reviewSubmissions", body: [
        "data": [
            "type": "reviewSubmissions",
            "attributes": ["platform": "IOS"],
            "relationships": ["app": ["data": ["type": "apps", "id": appID]]],
        ] as JSON,
    ])
    guard let createdID = id(created["data"] as? JSON) else { fail("App Store Connect returned no ID for the review submission") }
    submissionID = createdID
}
let versionForReview = ((reused?["relationships"] as? JSON)?["appStoreVersionForReview"] as? JSON)?["data"] as? JSON
if id(versionForReview) != versionID {
    try await api.call("POST", "/v1/reviewSubmissionItems", body: [
        "data": [
            "type": "reviewSubmissionItems",
            "relationships": [
                "reviewSubmission": ["data": ["type": "reviewSubmissions", "id": submissionID]],
                "appStoreVersion": ["data": ["type": "appStoreVersions", "id": versionID]],
            ],
        ] as JSON,
    ])
}
try await api.call("PATCH", "/v1/reviewSubmissions/\(submissionID)", body: [
    "data": ["type": "reviewSubmissions", "id": submissionID, "attributes": ["submitted": true]] as JSON,
])
print("Submitted \(version) for review. The App Store releases it once Apple approves it.")

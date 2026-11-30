import Foundation
import os

/// What Cabs did, for finding out later why something went wrong. Written to Apple's unified
/// log, which stays on the device: iOS keeps and trims it, and nothing is sent anywhere. Read it
/// in Console on a Mac or from a sysdiagnose (README, "Logs").
///
/// The log can leave the phone in a sysdiagnose, so only what isn't personal is marked public:
/// paths with ids, status codes, error messages. Never tokens, passwords, the server's address,
/// titles or search terms.
extension Logger {
    private static let subsystem = "com.mosattler.cabs"

    static let network = Logger(subsystem: subsystem, category: "network")
    static let playback = Logger(subsystem: subsystem, category: "playback")
    static let downloads = Logger(subsystem: subsystem, category: "downloads")
}

extension ProgressKey {
    /// "item" or "item/episode".
    var logID: String { [itemID, episodeID].compactMap(\.self).joined(separator: "/") }
}

extension Error {
    /// The message, and the domain and code that say which system error it was, followed by
    /// the error underneath (AVFoundation's errors carry the one from Core Media).
    var logDescription: String {
        let error = self as NSError
        let text = "\(localizedDescription) (\(error.domain) \(error.code))"
        guard let underlying = error.userInfo[NSUnderlyingErrorKey] as? any Error else { return text }
        return "\(text), from \(underlying.logDescription)"
    }
}

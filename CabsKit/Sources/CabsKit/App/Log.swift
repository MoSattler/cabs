import CoreTransferable
import Foundation
import OSLog
import UniformTypeIdentifiers

/// What Cabs did, for finding out later why something went wrong. Written to Apple's unified
/// log, which stays on the device: iOS keeps and trims it, and nothing is sent anywhere. Read it
/// in Console on a Mac, from a sysdiagnose (CONTRIBUTING.md, "Logs"), or share it from Settings
/// (`DiagnosticLog`).
///
/// The log can leave the phone, so only what isn't personal is marked public: paths with ids,
/// status codes, error messages. Never tokens, passwords, the server's address, titles or
/// search terms.
extension Logger {
    static let subsystem = "com.mosattler.cabs"

    static let network = Logger(subsystem: subsystem, category: "network")
    static let playback = Logger(subsystem: subsystem, category: "playback")
    static let downloads = Logger(subsystem: subsystem, category: "downloads")
}

/// Cabs' log as a text file, for Settings › Share diagnostic log. iOS lets an app read only what
/// its own process wrote, so the file covers the time since Cabs last started; anything
/// older is in a sysdiagnose. Read when the person picks where to send it, not before.
struct DiagnosticLog: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .plainText) { _ in Data(try text().utf8) }
            .suggestedFileName("Cabs log.txt")
    }

    /// A line naming the build and system, then one line per entry, oldest first. Values the
    /// log keeps private stay redacted, as they are in Console.
    static func text() throws -> String {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let entries = try store.getEntries(matching: NSPredicate(format: "subsystem == %@", Logger.subsystem))
        let time = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let header = "Cabs \(About.version() ?? "") on iOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion), since Cabs last started"
        let lines = entries.compactMap { $0 as? OSLogEntryLog }.map { entry in
            "\(entry.date.formatted(time)) \(entry.category) \(entry.level.name): \(entry.composedMessage)"
        }
        return ([header] + lines).joined(separator: "\n") + "\n"
    }
}

private extension OSLogEntryLog.Level {
    var name: String {
        switch self {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        default: "default"
        }
    }
}

enum Log {
    /// "15 s", or "unknown" for a time AVPlayer doesn't know (NaN or infinite).
    static func seconds(_ value: Double) -> String {
        value.isFinite ? "\(Int(value)) s" : "unknown"
    }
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

import Foundation
import Network
import Observation
import os

/// Keeps what is in the Queue on the device for offline listening, and nothing else: every audio
/// file plus the chapter list, in Application Support/Cabs/Downloads/<user id>/ (left out of
/// backups). In the app the URLSession is a background session, so downloads carry on while
/// the app is suspended.
@MainActor
@Observable
public final class DownloadManager {
    public struct Download: Codable, Equatable, Identifiable, Sendable {
        public internal(set) var entry: MediaEntry
        var chapters: [Chapter]
        let duration: Double
        let folder: String
        var tracks: [Track]
        var failed = false

        public var id: ProgressKey { entry.id }
        public var isComplete: Bool { tracks.allSatisfy(\.isDone) }
        var bytes: Int64 { tracks.compactMap(\.size).reduce(0, +) }

        struct Track: Codable, Equatable, Sendable {
            let index: Int
            let startOffset: Double
            let duration: Double
            /// `api/items/<item>/file/<ino>/download` on the server.
            let path: String
            let fileName: String
            let size: Int64?
            var isDone = false
            /// Asked for again after the server refused an expired token; once per file.
            var wasReauthorized: Bool?
        }
    }

    public enum State: Equatable {
        case none
        case downloading(fraction: Double)
        /// Not finished, and the phone is on a network downloads don't use (see `start`). They
        /// go on by themselves on one they do.
        case waiting(Wait)
        case failed
        case done
    }

    /// Why unfinished downloads don't run on the network the phone is on.
    public enum Wait: Equatable, Sendable {
        /// Mobile data, a hotspot or no connection, while downloads are on Wi-Fi only.
        case wifi
        /// No connection, while downloads may use mobile data too.
        case connection
        /// Low Data Mode, which holds downloads on any network.
        case lowDataMode
    }

    /// What `NWPathMonitor` last said about the network.
    struct Network: Equatable {
        var isOnline = true
        /// Mobile data or a personal hotspot.
        var isExpensive = false
        /// Low Data Mode.
        var isConstrained = false
    }

    /// Called when the system has delivered all background download events (set by the app delegate).
    public static var backgroundEventsCompletion: (() -> Void)?

    private(set) var downloads: [ProgressKey: Download] = [:]
    private var received: [ProgressKey: [Int: Int64]] = [:]
    /// Queue entries being looked at for an automatic download, and those that can't have one
    /// (no permission, or a format that only streams); not asked about again this launch.
    private var considering: Set<ProgressKey> = []
    private var unavailable: Set<ProgressKey> = []
    /// The network, followed with `NWPathMonitor`.
    var network = Network()
    private let pathMonitor = NWPathMonitor()

    /// Whether downloads may use mobile data and personal hotspots as well as Wi-Fi (Settings).
    /// Low Data Mode holds them either way. Kept for this device, all accounts.
    public var overCellular: Bool {
        didSet {
            guard overCellular != oldValue else { return }
            defaults.set(overCellular, forKey: Preferences.downloadOverCellularKey)
            Logger.downloads.notice("Downloads over cellular \(self.overCellular ? "on" : "off", privacy: .public)")
            askingAgain = Task { [previous = askingAgain] in
                await previous?.value
                await askAgainForFilesOnOtherNetworks()
            }
        }
    }
    /// The latest pass of `askAgainForFilesOnOtherNetworks`; one runs at a time.
    private var askingAgain: Task<Void, Never>?
    private let defaults: UserDefaults

    private let client: APIClient
    private let root: URL
    private let delegate: Delegate
    private let session: URLSession

    public init(client: APIClient, root: URL, configuration: URLSessionConfiguration, defaults: UserDefaults = .standard) {
        self.client = client
        self.root = root
        self.defaults = defaults
        overCellular = defaults.bool(forKey: Preferences.downloadOverCellularKey)
        delegate = Delegate(root: root)
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = root
        try? excluded.setResourceValues(values)
        if let data = try? Data(contentsOf: manifestURL), let stored = try? JSONDecoder().decode([Download].self, from: data) {
            downloads = Dictionary(stored.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        }
        delegate.manager = self
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let network = Network(isOnline: path.status == .satisfied, isExpensive: path.isExpensive, isConstrained: path.isConstrained)
            MainActor.assumeIsolated { self?.network = network }
        }
        pathMonitor.start(queue: .main)
        // Only downloads from an earlier launch can be orphans; ones added from now on are not.
        let unfinished = downloads.values.filter { !$0.isComplete }.map(\.id)
        Task { await markOrphansFailed(among: unfinished) }
    }

    deinit {
        pathMonitor.cancel()
    }

    public static func backgroundConfiguration(userID: String) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: "app.cabs.downloads.\(userID)")
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        return configuration
    }

    private var manifestURL: URL { root.appending(path: "downloads.json") }

    // MARK: Reading

    public func state(of key: ProgressKey) -> State {
        guard let download = downloads[key] else { return .none }
        if download.isComplete { return .done }
        if download.failed { return .failed }
        if let wait = Self.wait(on: network, overCellular: overCellular) { return .waiting(wait) }
        let expected = download.bytes
        let got = download.tracks.filter(\.isDone).compactMap(\.size).reduce(0, +) + (received[key]?.values.reduce(0, +) ?? 0)
        return .downloading(fraction: expected > 0 ? min(Double(got) / Double(expected), 1) : 0)
    }

    /// What keeps unfinished downloads from running on `network`, given the networks `start`
    /// lets them use; nil when nothing does.
    nonisolated static func wait(on network: Network, overCellular: Bool) -> Wait? {
        if !network.isOnline { return overCellular ? .connection : .wifi }
        if network.isExpensive && !overCellular { return .wifi }
        if network.isConstrained { return .lowDataMode }
        return nil
    }

    public var completed: [Download] {
        downloads.values.filter(\.isComplete).sorted { $0.entry.title < $1.entry.title }
    }

    var totalBytes: Int64 { completed.map(\.bytes).reduce(0, +) }

    /// Everything the player needs to play a finished download without the server.
    func localPlayback(for key: ProgressKey) -> (download: Download, tracks: [AudioTrack], urls: [URL])? {
        guard let download = downloads[key], download.isComplete else { return nil }
        let folder = root.appending(path: download.folder, directoryHint: .isDirectory)
        let tracks = download.tracks.map { AudioTrack(index: $0.index, startOffset: $0.startOffset, duration: $0.duration, mimeType: nil) }
        return (download, tracks, download.tracks.map { folder.appending(path: $0.fileName) })
    }

    // MARK: Changing

    /// Keeps the Queue on the device and only the Queue: fetches what is missing, and removes
    /// every download that is not in it (`playing` stays until it is unloaded).
    func keepDownloaded(_ entries: [MediaEntry], playing: ProgressKey?) {
        let wanted = Set(entries.map(\.id))
        for download in downloads.values where !wanted.contains(download.id) && download.id != playing {
            delete(download.id)
        }
        let missing = entries.filter { downloads[$0.id] == nil && !considering.contains($0.id) && !unavailable.contains($0.id) }
        guard !missing.isEmpty else { return }
        considering.formUnion(missing.map(\.id))
        Task {
            for entry in missing {
                do {
                    try await download(entry.item, episode: entry.episode)
                } catch let error as CabsError where error == .downloadNotAllowed || error == .formatNotDownloadable {
                    Logger.downloads.notice("Not downloading \(entry.id.logID, privacy: .public): \(error.logDescription, privacy: .public)")
                    unavailable.insert(entry.id)
                } catch {
                    // No connection, say: the next change to the Queue tries again.
                    Logger.downloads.error("Couldn't download \(entry.id.logID, privacy: .public): \(error.logDescription, privacy: .public)")
                }
                considering.remove(entry.id)
            }
        }
    }

    /// Fetches a book or an episode. The Queue decides what is fetched: `keepDownloaded` calls this.
    public func download(_ item: LibraryItem, episode: Episode? = nil) async throws {
        let key = ProgressKey(itemID: item.id, episodeID: episode?.id)
        guard downloads[key] == nil else { return }
        guard try await client.canDownload() else { throw CabsError.downloadNotAllowed }
        let detail = try await client.item(item.id)
        let files: [AudioTrack], chapters: [Chapter], duration: Double
        if let episode {
            guard let full = detail.media.episodes?.first(where: { $0.id == episode.id }), let track = full.audioTrack else { throw CabsError.unexpectedResponse }
            files = [track]
            chapters = full.chapters ?? []
            duration = full.duration ?? track.duration
        } else {
            files = detail.media.tracks ?? []
            chapters = detail.media.chapters ?? []
            duration = detail.media.duration ?? files.map(\.duration).reduce(0, +)
        }
        // Only formats Cabs plays as they are get downloaded; the rest only stream, converted by the server.
        guard files.allSatisfy({ supportedMimeTypes.contains($0.mimeType ?? "") }) else { throw CabsError.formatNotDownloadable }
        // A second tap while the details were loading already started it.
        guard downloads[key] == nil else { return }
        let tracks = try files.map { file in
            guard let ino = file.ino else { throw CabsError.unexpectedResponse }
            return Download.Track(
                index: file.index, startOffset: file.startOffset, duration: file.duration,
                path: "api/items/\(item.id)/file/\(ino)/download",
                fileName: "\(file.index)\(file.metadata?.ext ?? ".audio")", size: file.metadata?.size
            )
        }
        guard !tracks.isEmpty else { throw CabsError.unexpectedResponse }
        let folder = [item.id, episode?.id].compactMap(\.self).joined(separator: "_")
        downloads[key] = Download(entry: MediaEntry(item: item, episode: episode), chapters: chapters, duration: duration, folder: folder, tracks: tracks)
        save()
        await start(key)
    }

    /// Takes over what the server now says about the downloads: titles, covers, chapters.
    func update(_ details: [ProgressKey: MediaDetails]) {
        var updated = downloads
        for (key, details) in details {
            guard var download = updated[key] else { continue }
            download.entry = details.entry
            download.chapters = details.chapters(forFiles: download.tracks.map(\.duration)) ?? download.chapters
            updated[key] = download
        }
        guard updated != downloads else { return }
        downloads = updated
        save()
    }

    /// Starts again what's left of a failed download.
    public func retry(_ key: ProgressKey) async {
        guard var download = downloads[key], download.failed else { return }
        download.failed = false
        for index in download.tracks.indices { download.tracks[index].wasReauthorized = nil }
        downloads[key] = download
        try? await client.authorize() // renews the access token if it ran out meanwhile
        await start(key)
    }

    public func delete(_ key: ProgressKey) {
        guard let download = downloads.removeValue(forKey: key) else { return }
        received[key] = nil
        session.getAllTasks { tasks in
            for task in tasks where Target(task.taskDescription)?.key == key { task.cancel() }
        }
        try? FileManager.default.removeItem(at: root.appending(path: download.folder, directoryHint: .isDirectory))
        save()
    }

    /// Stops all transfers (signing out). Finished downloads stay on disk.
    public func stop() {
        session.invalidateAndCancel()
    }

    private func start(_ key: ProgressKey) async {
        guard let download = downloads[key] else { return }
        for track in download.tracks where !track.isDone {
            guard await start(track, of: download) else { return }
        }
    }

    /// Asks for one file. False (and the download marked failed) when no request could be made.
    private func start(_ track: Download.Track, of download: Download) async -> Bool {
        do {
            var request = try await client.authorizedRequest(track.path)
            // Downloads start by themselves: on Wi-Fi, or on mobile data and hotspots too if
            // Settings allows it, and never in Low Data Mode.
            request.allowsExpensiveNetworkAccess = overCellular
            request.allowsConstrainedNetworkAccess = false
            guard downloads[download.id] != nil else { return false } // removed meanwhile
            let task = session.downloadTask(with: request)
            task.taskDescription = Target(key: download.id, index: track.index, folder: download.folder, fileName: track.fileName).encoded
            task.resume()
            return true
        } catch {
            Logger.downloads.error("Couldn't ask for file \(track.index) of \(download.id.logID, privacy: .public): \(error.logDescription, privacy: .public)")
            downloads[download.id]?.failed = true
            save()
            return false
        }
    }

    /// A file's request fixes the networks it may use, so after `overCellular` changes, each
    /// file still on its way is asked for again; one partway through starts over.
    private func askAgainForFilesOnOtherNetworks() async {
        let stale = await session.allTasks.filter {
            ($0.state == .running || $0.state == .suspended) && $0.originalRequest?.allowsExpensiveNetworkAccess != overCellular
        }
        for task in stale { task.cancel() }
        for target in stale.compactMap({ Target($0.taskDescription) }) {
            guard let download = downloads[target.key], !download.failed,
                  let track = download.tracks.first(where: { $0.index == target.index }), !track.isDone
            else { continue }
            received[target.key]?[target.index] = nil
            _ = await start(track, of: download)
        }
    }

    // MARK: Delegate callbacks

    fileprivate func progress(_ target: Target, written: Int64) {
        guard downloads[target.key] != nil else { return }
        received[target.key, default: [:]][target.index] = written
    }

    fileprivate func finished(_ target: Target) {
        guard var download = downloads[target.key], let index = download.tracks.firstIndex(where: { $0.index == target.index }) else {
            // Removed while this file was arriving: don't leave it behind.
            try? FileManager.default.removeItem(at: root.appending(path: target.folder, directoryHint: .isDirectory))
            return
        }
        download.tracks[index].isDone = true
        downloads[target.key] = download
        received[target.key]?[target.index] = nil
        save()
    }

    /// The file's token had expired by the time its turn came (many files, slow connection):
    /// ask once more with a fresh one.
    fileprivate func unauthorized(_ target: Target) {
        guard var download = downloads[target.key], let index = download.tracks.firstIndex(where: { $0.index == target.index }),
              download.tracks[index].wasReauthorized != true
        else { return failed(target) }
        download.tracks[index].wasReauthorized = true
        downloads[target.key] = download
        received[target.key]?[target.index] = nil
        save()
        Task {
            try? await client.authorize() // renews the access token
            _ = await start(download.tracks[index], of: download)
        }
    }

    fileprivate func failed(_ target: Target) {
        guard downloads[target.key] != nil else { return }
        downloads[target.key]?.failed = true
        received[target.key]?[target.index] = nil
        save()
    }

    /// After a relaunch, unfinished downloads with nothing transferring need a retry.
    private func markOrphansFailed(among unfinished: [ProgressKey]) async {
        guard !unfinished.isEmpty else { return }
        let running = Set(await session.allTasks.compactMap { Target($0.taskDescription)?.key })
        for key in unfinished where !running.contains(key) && downloads[key]?.isComplete == false {
            downloads[key]?.failed = true
        }
        save()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try JSONEncoder().encode(Array(downloads.values)).write(to: manifestURL, options: .atomic)
        } catch {
            // The files are there; the list is rebuilt on the next change.
        }
    }
}

/// Which file a URLSession task is for, kept in its `taskDescription` so it survives relaunches.
private struct Target: Codable, Sendable {
    let key: ProgressKey
    let index: Int
    let folder: String
    let fileName: String

    init(key: ProgressKey, index: Int, folder: String, fileName: String) {
        self.key = key
        self.index = index
        self.folder = folder
        self.fileName = fileName
    }

    init?(_ description: String?) {
        guard let data = description?.data(using: .utf8), let target = try? JSONDecoder().decode(Target.self, from: data) else { return nil }
        self = target
    }

    var encoded: String { String(decoding: (try? JSONEncoder().encode(self)) ?? Data(), as: UTF8.self) }
}

/// URLSession calls back on its own queue; the file must be moved before the callback returns.
private final class Delegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let root: URL
    weak var manager: DownloadManager?

    init(root: URL) {
        self.root = root
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let target = Target(downloadTask.taskDescription) else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let folder = root.appending(path: target.folder, directoryHint: .isDirectory)
        let destination = folder.appending(path: target.fileName)
        let moved: Bool
        if (200..<300).contains(status) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            moved = (try? FileManager.default.moveItem(at: location, to: destination)) != nil
        } else {
            moved = false
        }
        if !moved {
            Logger.downloads.error("File \(target.index) of \(target.key.logID, privacy: .public) not kept: status \(status)")
        }
        Task { @MainActor [weak self] in
            if moved {
                self?.manager?.finished(target)
            } else if status == 401 {
                self?.manager?.unauthorized(target)
            } else {
                self?.manager?.failed(target)
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let target = Target(downloadTask.taskDescription) else { return }
        Task { @MainActor [weak self] in self?.manager?.progress(target, written: totalBytesWritten) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let target = Target(task.taskDescription), (error as? URLError)?.code != .cancelled else { return }
        Logger.downloads.error("File \(target.index) of \(target.key.logID, privacy: .public) failed: \(error.logDescription, privacy: .public)")
        Task { @MainActor [weak self] in self?.manager?.failed(target) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            DownloadManager.backgroundEventsCompletion?()
            DownloadManager.backgroundEventsCompletion = nil
        }
    }
}

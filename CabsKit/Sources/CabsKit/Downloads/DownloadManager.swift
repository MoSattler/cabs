import Foundation
import Observation

/// Downloads books and episodes for offline listening: every audio file plus the chapter list,
/// in Application Support/Cabs/Downloads/<user id>/ (left out of backups). In the app the
/// URLSession is a background session, so downloads carry on while the app is suspended.
@MainActor
@Observable
public final class DownloadManager {
    public struct Download: Codable, Identifiable, Sendable {
        public let entry: MediaEntry
        let chapters: [Chapter]
        let duration: Double
        let folder: String
        var tracks: [Track]
        var failed = false

        public var id: ProgressKey { entry.id }
        public var isComplete: Bool { tracks.allSatisfy(\.isDone) }
        var bytes: Int64 { tracks.compactMap(\.size).reduce(0, +) }

        struct Track: Codable, Sendable {
            let index: Int
            let startOffset: Double
            let duration: Double
            /// `/api/items/:id/file/:ino` on the server.
            let path: String
            let fileName: String
            let size: Int64?
            var isDone = false
        }
    }

    public enum State: Equatable {
        case none
        case downloading(fraction: Double)
        case failed
        case done
    }

    /// Called when the system has delivered all background download events (set by the app delegate).
    public static var backgroundEventsCompletion: (() -> Void)?

    private(set) var downloads: [ProgressKey: Download] = [:]
    private var received: [ProgressKey: [Int: Int64]] = [:]

    private let client: APIClient
    private let root: URL
    private let delegate: Delegate
    private let session: URLSession

    public init(client: APIClient, root: URL, configuration: URLSessionConfiguration) {
        self.client = client
        self.root = root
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
        Task { await markOrphansFailed() }
    }

    /// Application Support/Cabs/Downloads/<user id>/
    public static func root(userID: String) -> URL {
        URL.applicationSupportDirectory
            .appending(path: "Cabs/Downloads", directoryHint: .isDirectory)
            .appending(path: userID, directoryHint: .isDirectory)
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
        let expected = download.bytes
        let got = download.tracks.filter(\.isDone).compactMap(\.size).reduce(0, +) + (received[key]?.values.reduce(0, +) ?? 0)
        return .downloading(fraction: expected > 0 ? min(Double(got) / Double(expected), 1) : 0)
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

    public func download(_ item: LibraryItem, episode: Episode? = nil) async throws {
        let key = ProgressKey(itemID: item.id, episodeID: episode?.id)
        guard downloads[key] == nil else { return }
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
        let tracks = try files.map { file in
            guard let path = file.contentUrl else { throw CabsError.unexpectedResponse }
            return Download.Track(
                index: file.index, startOffset: file.startOffset, duration: file.duration, path: path,
                fileName: "\(file.index)\(file.metadata?.ext ?? ".audio")", size: file.metadata?.size
            )
        }
        guard !tracks.isEmpty else { throw CabsError.unexpectedResponse }
        let folder = [item.id, episode?.id].compactMap(\.self).joined(separator: "_")
        downloads[key] = Download(entry: MediaEntry(item: item, episode: episode), chapters: chapters, duration: duration, folder: folder, tracks: tracks)
        save()
        await start(key)
    }

    /// Starts again what's left of a failed download.
    public func retry(_ key: ProgressKey) async {
        guard downloads[key]?.failed == true else { return }
        downloads[key]?.failed = false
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
            do {
                let request = try await client.authorizedRequest(track.path)
                let task = session.downloadTask(with: request)
                task.taskDescription = Target(key: key, index: track.index, folder: download.folder, fileName: track.fileName).encoded
                task.resume()
            } catch {
                downloads[key]?.failed = true
                save()
                return
            }
        }
    }

    // MARK: Delegate callbacks

    fileprivate func progress(_ target: Target, written: Int64) {
        guard downloads[target.key] != nil else { return }
        received[target.key, default: [:]][target.index] = written
    }

    fileprivate func finished(_ target: Target) {
        guard var download = downloads[target.key], let index = download.tracks.firstIndex(where: { $0.index == target.index }) else { return }
        download.tracks[index].isDone = true
        downloads[target.key] = download
        received[target.key]?[target.index] = nil
        save()
    }

    fileprivate func failed(_ target: Target) {
        guard downloads[target.key] != nil else { return }
        downloads[target.key]?.failed = true
        received[target.key]?[target.index] = nil
        save()
    }

    /// After a relaunch, unfinished downloads with nothing transferring need a retry.
    private func markOrphansFailed() async {
        let running = Set(await session.allTasks.compactMap { Target($0.taskDescription)?.key })
        for (key, download) in downloads where !download.isComplete && !running.contains(key) {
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
        Task { @MainActor [weak self] in
            if moved { self?.manager?.finished(target) } else { self?.manager?.failed(target) }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let target = Target(downloadTask.taskDescription) else { return }
        Task { @MainActor [weak self] in self?.manager?.progress(target, written: totalBytesWritten) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let target = Target(task.taskDescription), (error as? URLError)?.code != .cancelled else { return }
        Task { @MainActor [weak self] in self?.manager?.failed(target) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            DownloadManager.backgroundEventsCompletion?()
            DownloadManager.backgroundEventsCompletion = nil
        }
    }
}

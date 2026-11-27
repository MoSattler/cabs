import AVFoundation
import Foundation
import Observation

/// Plays one book or episode at a time, through an Audiobookshelf playback session when the
/// server can be reached, from downloaded files when they're there, or both.
///
/// A multi-file book is one AVQueuePlayer item per file, starting at the file that holds the
/// resume point; `Timeline` turns that into one time line. Position and real seconds listened
/// go to the server every 15 seconds of listening, on pause, and when the session closes.
/// Every position is also put in the outbox first, so nothing is lost offline.
@MainActor
@Observable
public final class Player {
    public enum SleepTimer: Equatable, Sendable {
        case off
        case until(Date)
        case endOfChapter
    }

    var skipBackSeconds: Double { Preferences.skipBack }
    var skipForwardSeconds: Double { Preferences.skipForward }
    static let speeds: [Float] = [1.0, 1.2, 1.5, 1.8, 2.0, 0.8]
    static let syncInterval: Double = 15

    /// What's loaded: titles for the screens, the item for its cover.
    struct Loaded: Equatable {
        let key: ProgressKey
        let title: String
        let author: String?
        /// The book, or the episode's show.
        let item: LibraryItem
        /// Playing downloaded files.
        let isLocal: Bool

        var isEpisode: Bool { key.episodeID != nil }
    }

    private(set) var loaded: Loaded?
    private(set) var timeline: Timeline?
    /// Whether the person wants it playing; the audio may still be buffering.
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var currentTime: Double = 0
    private(set) var rate: Float = Preferences.defaultRate
    private(set) var sleepTimer: SleepTimer = .off
    var errorMessage: String?

    var duration: Double { timeline?.duration ?? 0 }
    var currentChapter: Chapter? { timeline?.chapter(at: currentTime) }

    let queue: QueueStore
    let downloads: DownloadManager
    let outbox: ProgressOutbox
    /// The server's listening session; nil when playing a download offline.
    private var session: PlaybackSession?
    private var trackURLs: [URL] = []
    private let client: APIClient
    private let deviceID: String
    let avPlayer = AVQueuePlayer()
    private var trackOfItem: [ObjectIdentifier: Int] = [:]
    private var timeObserver: Any?
    private var lastTick: Date?
    private var listenedSinceSync: Double = 0
    private var syncTask: Task<Void, Never>?
    private var sleepAt: Double?
    private var nowPlayingChapterID: Int?
    private let nowPlaying = NowPlaying()

    init(client: APIClient, queue: QueueStore, downloads: DownloadManager, outbox: ProgressOutbox, deviceID: String = Player.storedDeviceID()) {
        self.client = client
        self.queue = queue
        self.downloads = downloads
        self.outbox = outbox
        self.deviceID = deviceID
        avPlayer.actionAtItemEnd = .advance
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let finished = (note.object as AnyObject?).map(ObjectIdentifier.init)
                let failed = name == AVPlayerItem.failedToPlayToEndTimeNotification
                MainActor.assumeIsolated { self?.itemEnded(finished, failed: failed) }
            }
        }
        nowPlaying.connect(self)
        observeAudioSession()
    }

    /// A stable id for this install, so the server sees one device across launches.
    static func storedDeviceID() -> String {
        if let id = UserDefaults.standard.string(forKey: "deviceID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "deviceID")
        return id
    }

    func isCurrent(_ item: LibraryItem, episode: Episode? = nil) -> Bool {
        currentKey == ProgressKey(itemID: item.id, episodeID: episode?.id)
    }

    // MARK: Controls

    var currentKey: ProgressKey? { loaded?.key }

    /// Starts `item` (or one of its episodes) where the person left off, at the top of the
    /// Queue; resumes it if it's already loaded.
    func play(_ item: LibraryItem, episode: Episode? = nil) async {
        queue.moveToTop(item, episode: episode)
        if isCurrent(item, episode: episode) {
            resume()
            return
        }
        await closeSession()
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        let key = ProgressKey(itemID: item.id, episodeID: episode?.id)
        let local = downloads.localPlayback(for: key)
        do {
            // A session keeps the server up to date even for downloads; offline, the download plays alone.
            var session: PlaybackSession?
            do {
                session = try await client.startPlayback(itemID: item.id, episodeID: episode?.id, deviceID: deviceID)
            } catch CabsError.network(let message) {
                guard local != nil else { throw CabsError.network(message) }
            }
            if let session, local == nil, !session.isDirectPlay || session.audioTracks.isEmpty {
                try? await client.closeSession(session.id, currentTime: session.currentTime, timeListened: 0, duration: session.duration)
                throw CabsError.unsupportedAudioFormat
            }
            self.session = session
            if let local {
                timeline = Timeline(tracks: local.tracks, chapters: local.download.chapters, duration: local.download.duration)
                trackURLs = local.urls
            } else if let session {
                timeline = Timeline(tracks: session.audioTracks, chapters: session.chapters, duration: session.duration)
                trackURLs = timeline?.tracks.map { client.trackURL(session: session, track: $0) } ?? []
            }
            loaded = Loaded(
                key: key,
                title: session?.displayTitle ?? episode?.title ?? item.title,
                author: session?.displayAuthor ?? item.author,
                item: session?.libraryItem ?? item,
                isLocal: local != nil
            )
            // A position listened offline and not sent yet is newer than the server's.
            let start = outbox.position(for: key)?.currentTime ?? session?.currentTime ?? 0
            await load(at: start)
            resume()
            nowPlaying.loadArtwork(for: loaded?.item, client: client)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func resume() {
        guard loaded != nil else { return }
        if currentTime >= duration - 0.5 {
            // Finished: start over rather than sit at the end.
            Task { await seek(to: 0); start() }
            return
        }
        start()
    }

    func pause() {
        guard isPlaying else { return }
        avPlayer.pause()
        countListening()
        isPlaying = false
        lastTick = nil
        sync()
        updateNowPlaying()
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func skip(by seconds: Double) async {
        await seek(to: currentTime + seconds)
    }

    func nextChapter() async {
        guard let timeline, let start = timeline.nextChapterStart(after: currentTime) else { return }
        await seek(to: start)
    }

    func previousChapter() async {
        guard let timeline else { return }
        await seek(to: timeline.previousChapterStart(before: currentTime))
    }

    func seek(to time: Double) async {
        guard let timeline else { return }
        let target = timeline.clamp(time)
        let (track, offset) = timeline.locate(target)
        currentTime = target
        if let current = avPlayer.currentItem, trackOfItem[ObjectIdentifier(current)] == track {
            await avPlayer.seek(to: CMTime(seconds: offset, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            await load(at: target)
            if isPlaying { avPlayer.playImmediately(atRate: rate) }
        }
        if case .endOfChapter = sleepTimer { sleepAt = currentChapter?.end ?? duration }
        updateNowPlaying()
    }

    func setRate(_ rate: Float) {
        self.rate = rate
        avPlayer.defaultRate = rate
        if isPlaying { avPlayer.rate = rate }
        updateNowPlaying()
    }

    func cycleRate() {
        let index = Self.speeds.firstIndex(of: rate).map { $0 + 1 } ?? 0
        setRate(Self.speeds[index % Self.speeds.count])
    }

    func setSleepTimer(_ timer: SleepTimer) {
        sleepTimer = timer
        sleepAt = timer == .endOfChapter ? (currentChapter?.end ?? duration) : nil
    }

    /// Stops and closes the session (sign-out, or the player going away).
    func stop() async {
        await closeSession()
        nowPlaying.clear()
    }

    // MARK: Engine

    private func start() {
        activateAudioSession()
        avPlayer.playImmediately(atRate: rate)
        isPlaying = true
        lastTick = Date()
        updateNowPlaying()
    }

    /// Queues the files from the one holding `time` to the end, positioned at `time`.
    private func load(at time: Double) async {
        guard let timeline, trackURLs.count == timeline.tracks.count else { return }
        avPlayer.removeAllItems()
        trackOfItem = [:]
        let (first, offset) = timeline.locate(time)
        for position in first..<timeline.tracks.count {
            let item = AVPlayerItem(url: trackURLs[position])
            trackOfItem[ObjectIdentifier(item)] = position
            avPlayer.insert(item, after: nil)
        }
        currentTime = timeline.clamp(time)
        if offset > 0 {
            await avPlayer.seek(to: CMTime(seconds: offset, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    private func tick() {
        guard let timeline, let current = avPlayer.currentItem, let track = trackOfItem[ObjectIdentifier(current)] else { return }
        let seconds = current.currentTime().seconds
        if seconds.isFinite {
            currentTime = timeline.clamp(timeline.tracks[track].startOffset + seconds)
        }
        if current.status == .failed {
            itemEnded(ObjectIdentifier(current), failed: true)
            return
        }
        // Pauses from outside (calls, unplugged headphones) arrive as audio session
        // notifications; the player's own status also reads paused between two files.
        countListening()
        if listenedSinceSync >= Self.syncInterval { sync() }
        checkSleepTimer()
        if currentChapter?.id != nowPlayingChapterID { updateNowPlaying() }
    }

    private func itemEnded(_ id: ObjectIdentifier?, failed: Bool) {
        guard let id, let position = trackOfItem[id], let timeline else { return }
        if failed {
            pause()
            errorMessage = "Playback stopped: the server didn't send the audio."
            return
        }
        guard position == timeline.tracks.count - 1 else { return } // AVQueuePlayer moves to the next file by itself
        countListening()
        currentTime = timeline.duration
        isPlaying = false
        lastTick = nil
        sync()
        updateNowPlaying()
        // Finished: off the Queue (and the device, if so set), and on to what's next.
        if let finished = currentKey {
            queue.remove(finished)
            if Preferences.removeFinishedDownloads { downloads.delete(finished) }
        }
        if let next = queue.entries.first {
            Task { await play(next.item, episode: next.episode) }
        }
    }

    private func checkSleepTimer() {
        switch sleepTimer {
        case .until(let date) where Date() >= date:
            sleepTimer = .off
            pause()
        case .endOfChapter where currentTime >= (sleepAt ?? .infinity) - 0.25:
            sleepTimer = .off
            sleepAt = nil
            pause()
        default:
            break
        }
    }

    /// Adds the wall-clock time since the last tick, which is what the server counts as listened.
    private func countListening() {
        let now = Date()
        if isPlaying, let lastTick {
            listenedSinceSync += min(now.timeIntervalSince(lastTick), 5)
        }
        lastTick = isPlaying ? now : nil
    }

    /// Records the position in the outbox, then sends it with the listened time. Syncs run one
    /// after another, so an older position never lands after a newer one. A session the server
    /// lost falls back to saving progress; without a session (offline) it waits in the outbox.
    private func sync() {
        guard let loaded else { return }
        let listened = listenedSinceSync
        listenedSinceSync = 0
        let time = currentTime, duration = self.duration, client = self.client, outbox = self.outbox
        let recordedAt = outbox.record(loaded.key, currentTime: time, duration: duration)
        guard let session else { return }
        let previous = syncTask
        syncTask = Task {
            await previous?.value
            do {
                try await client.syncSession(session.id, currentTime: time, timeListened: listened, duration: duration)
                outbox.delivered(loaded.key, recordedAt: recordedAt)
            } catch CabsError.server(status: 404) {
                if (try? await client.updateProgress(itemID: loaded.key.itemID, episodeID: loaded.key.episodeID, currentTime: time, duration: duration)) != nil {
                    outbox.delivered(loaded.key, recordedAt: recordedAt)
                }
            } catch {
                listenedSinceSync += listened // try again with the next sync
            }
        }
    }

    private func closeSession() async {
        guard let loaded else { return }
        if isPlaying {
            avPlayer.pause()
            countListening()
            isPlaying = false
        }
        let listened = listenedSinceSync
        listenedSinceSync = 0
        let recordedAt = outbox.record(loaded.key, currentTime: currentTime, duration: duration)
        await syncTask?.value
        if let session, (try? await client.closeSession(session.id, currentTime: currentTime, timeListened: listened, duration: duration)) != nil {
            outbox.delivered(loaded.key, recordedAt: recordedAt)
        }
        avPlayer.removeAllItems()
        trackOfItem = [:]
        trackURLs = []
        self.session = nil
        self.loaded = nil
        timeline = nil
        sleepTimer = .off
        sleepAt = nil
    }

    private func updateNowPlaying() {
        nowPlayingChapterID = currentChapter?.id
        nowPlaying.update(from: self)
    }

    // MARK: Audio session (iOS)

    private func activateAudioSession() {
        #if os(iOS)
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
        try? audio.setActive(true)
        #endif
    }

    private func observeAudioSession() {
        #if os(iOS)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map { AVAudioSession.InterruptionOptions(rawValue: $0) } ?? []
            MainActor.assumeIsolated {
                guard let self else { return }
                switch type {
                case .began: self.pause()
                case .ended where options.contains(.shouldResume): self.resume()
                default: break
                }
            }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            // Headphones or a car disconnected: the system stops the audio; record that as a pause.
            guard reason == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated { self?.pause() }
        }
        #endif
    }
}

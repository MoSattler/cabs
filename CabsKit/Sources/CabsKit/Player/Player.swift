import AVFoundation
import Foundation
import Observation

/// Plays one book or episode at a time, through an Audiobookshelf playback session when the
/// server can be reached, from downloaded files when they're there, or both.
///
/// A multi-file book is one AVQueuePlayer item per file, starting at the file that holds the
/// resume point; `Timeline` turns that into one time line. Position and real seconds listened
/// go to the server every 15 seconds of listening, on pause, and when the session closes.
/// Every position is also put in the outbox first, so nothing is lost offline. Formats
/// AVPlayer can't play come as one HLS stream that the server converts on the fly.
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
    private let shows: ShowSettingsStore
    /// The server's listening session; nil when playing a download offline.
    private var session: PlaybackSession?
    /// The pieces of the stream when the server converts the audio; nil for ordinary files.
    private var stream: [StreamSegment]?
    /// Where listening without a server session began.
    private var offlineStartTime: Double = 0
    private var trackURLs: [URL] = []
    private let client: APIClient
    private let deviceID: String
    private var playTask: Task<Void, Never>?
    private var playRequest = 0
    private var interruptedWhilePlaying = false
    let avPlayer = AVQueuePlayer()
    private var trackOfItem: [ObjectIdentifier: Int] = [:]
    private var timeObserver: Any?
    private var lastTick: Date?
    private var listenedSinceSync: Double = 0
    private var syncTask: Task<Void, Never>?
    private var sleepAt: Double?
    private var nowPlayingChapterID: Int?
    private let nowPlaying = NowPlaying()

    init(client: APIClient, queue: QueueStore, downloads: DownloadManager, outbox: ProgressOutbox, shows: ShowSettingsStore, deviceID: String) {
        self.client = client
        self.queue = queue
        self.downloads = downloads
        self.outbox = outbox
        self.shows = shows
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
        NotificationCenter.default.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.streamStalled() }
        }
        nowPlaying.connect(self)
        observeAudioSession()
    }

    func isCurrent(_ item: LibraryItem, episode: Episode? = nil) -> Bool {
        currentKey == ProgressKey(itemID: item.id, episodeID: episode?.id)
    }

    // MARK: Controls

    var currentKey: ProgressKey? { loaded?.key }

    /// Starts `item` (or one of its episodes) where the person left off, at the top of the
    /// Queue; resumes it if it's already loaded. Requests run one after another, and one that
    /// was overtaken by a newer request before it started is dropped.
    func play(_ item: LibraryItem, episode: Episode? = nil) async {
        queue.moveToTop(item, episode: episode)
        playRequest += 1
        let request = playRequest
        let previous = playTask
        isLoading = true
        let task = Task {
            await previous?.value
            guard request == playRequest else { return }
            await begin(item, episode: episode)
            isLoading = false
        }
        playTask = task
        await task.value
    }

    private func begin(_ item: LibraryItem, episode: Episode?) async {
        if isCurrent(item, episode: episode) {
            resume()
            return
        }
        await closeSession()
        errorMessage = nil
        let key = ProgressKey(itemID: item.id, episodeID: episode?.id)
        let local = downloads.localPlayback(for: key)
        // Listening done offline goes to the server first, so the session starts from the truth.
        await outbox.flush(client: client, deviceID: deviceID)
        do {
            // A session keeps the server up to date even for downloads; offline, the download plays alone.
            var session: PlaybackSession?
            do {
                session = try await client.startPlayback(itemID: item.id, episodeID: episode?.id, deviceID: deviceID)
            } catch CabsError.network(let message) {
                guard local != nil else { throw CabsError.network(message) }
            }
            if let session, local == nil, session.audioTracks.isEmpty {
                try? await client.closeSession(session.id, currentTime: session.currentTime, timeListened: 0, duration: session.duration)
                throw CabsError.unsupportedAudioFormat
            }
            self.session = session
            if let local {
                timeline = Timeline(tracks: local.tracks, chapters: local.download.chapters, duration: local.download.duration)
                trackURLs = local.urls
            } else if let session, session.isDirectPlay {
                timeline = Timeline(tracks: session.audioTracks, chapters: session.chapters, duration: session.duration)
                trackURLs = timeline?.tracks.map { client.trackURL(session: session, track: $0) } ?? []
            } else if let session {
                // The server converts the whole item into one HLS stream.
                let whole = AudioTrack(index: 1, startOffset: 0, duration: session.duration, mimeType: "application/vnd.apple.mpegurl")
                timeline = Timeline(tracks: [whole], chapters: session.chapters, duration: session.duration)
                trackURLs = [client.streamURL(session: session)]
                stream = try await client.streamSegments(session: session)
            }
            loaded = Loaded(
                key: key,
                title: session?.displayTitle ?? episode?.title ?? item.title,
                author: session?.displayAuthor ?? item.author,
                item: session?.libraryItem ?? item,
                isLocal: local != nil
            )
            let show = episode == nil ? nil : shows.settings(for: item.id)
            setRate(show?.speed ?? Preferences.defaultRate)
            // A position that still couldn't be sent is newer than the server's; with no server
            // at all, the last position this device knows.
            var start = outbox.position(for: key)?.currentTime ?? session?.currentTime ?? outbox.startPosition(for: key) ?? 0
            if let show, start < 1 {
                start = min(show.skipIntro, max(duration - 1, 0))
            }
            offlineStartTime = start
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
            await waitForStream(at: target)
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

    /// The speed button: the next speed, remembered for this podcast if it has its own speed,
    /// otherwise as the default speed.
    func cycleRate() {
        let index = Self.speeds.firstIndex(of: rate).map { $0 + 1 } ?? 0
        let next = Self.speeds[index % Self.speeds.count]
        if let key = loaded?.key, key.episodeID != nil, shows.settings(for: key.itemID).speed != nil {
            shows.update(key.itemID) { $0.speed = next }
        } else {
            UserDefaults.standard.set(Double(next), forKey: Preferences.defaultRateKey)
        }
        setRate(next)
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
        // A timer that ran out during a pause must not stop playback again right away.
        if case .until(let date) = sleepTimer, date <= Date() { sleepTimer = .off }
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
        await waitForStream(at: time)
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

    /// For a converted stream: waits (up to 15 s) until the server has made the piece that
    /// holds `time`. Asking for a piece also tells the server to convert from there, which is
    /// how seeking far ahead works. Without the wait AVPlayer gets a 404 and stalls.
    private func waitForStream(at time: Double) async {
        guard let url = stream?.last(where: { $0.start <= time })?.url else { return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "HEAD"
        for _ in 0..<50 {
            if let (_, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 { return }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    /// A stream that caught up with the server's conversion: wait for the next piece, carry on.
    private func streamStalled() {
        guard stream != nil, isPlaying else { return }
        Task {
            await seek(to: currentTime)
            if isPlaying { avPlayer.playImmediately(atRate: rate) }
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
        guard let session else {
            recordOffline(loaded, listened: listened)
            return
        }
        let recordedAt = outbox.record(loaded.key, currentTime: time, duration: duration)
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

    /// Without a server session: keeps what was listened (or where it was moved to) for later.
    /// Opening and closing without doing either leaves nothing to send.
    private func recordOffline(_ loaded: Loaded, listened: Double) {
        guard listened > 0 || abs(currentTime - offlineStartTime) > 1 else { return }
        outbox.recordOffline(loaded.key, title: loaded.title, startTime: offlineStartTime, currentTime: currentTime, duration: duration, listened: listened)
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
        if let session {
            let recordedAt = outbox.record(loaded.key, currentTime: currentTime, duration: duration)
            await syncTask?.value
            if (try? await client.closeSession(session.id, currentTime: currentTime, timeListened: listened, duration: duration)) != nil {
                outbox.delivered(loaded.key, recordedAt: recordedAt)
            }
        } else {
            recordOffline(loaded, listened: listened)
        }
        avPlayer.removeAllItems()
        trackOfItem = [:]
        trackURLs = []
        stream = nil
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
                case .began:
                    self.interruptedWhilePlaying = self.isPlaying
                    self.pause()
                case .ended:
                    // Only what the interruption stopped starts again, not what was paused before it.
                    if self.interruptedWhilePlaying, options.contains(.shouldResume) { self.resume() }
                    self.interruptedWhilePlaying = false
                default:
                    break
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

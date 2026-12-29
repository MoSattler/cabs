import AVFoundation
import Foundation
import Observation
import os

/// Plays one book or episode at a time, through an Audiobookshelf playback session when the
/// server can be reached, from downloaded files when they're there, or both.
///
/// A multi-file book is one AVQueuePlayer item per file, starting at the file that holds the
/// resume point; `Timeline` turns that into one time line. Position and real seconds listened
/// go to the server every 15 seconds of listening, on pause, on a move while paused, and when
/// the session closes, whenever there is something it hasn't heard. Listening without a session
/// (started offline, or with a server slow to answer) is kept in the outbox as a local session,
/// which is sent just as often. So is what a session couldn't deliver. What is paused here and
/// listened to elsewhere follows the server (`catchUp`). Formats AVPlayer can't play come as one
/// HLS stream that the server converts on the fly; AVPlayer plays that address as it is. A stream
/// whose session the server has given up goes on in a new one (`recover`).
@MainActor
@Observable
public final class Player {
    public enum SleepTimer: Equatable, Sendable {
        case off
        /// Stops at the date; `minutes` is what was chosen.
        case until(Date, minutes: Int)
        case endOfChapter

        /// What the lock screen says in place of the author while the timer runs, after
        /// Castro's: "💤 in 5 mins".
        func note(at now: Date) -> String? {
            switch self {
            case .off:
                return nil
            case .until(let date, _):
                let minutes = max(1, Int((date.timeIntervalSince(now) / 60).rounded(.up)))
                return "💤 in \(minutes) \(minutes == 1 ? "min" : "mins")"
            case .endOfChapter:
                return "💤 at the end of the chapter"
            }
        }
    }

    var skipBackSeconds: Double { Preferences.skipBack }
    var skipForwardSeconds: Double { Preferences.skipForward }
    /// Castro's speeds: 0.8× to 2.2× in steps of a tenth.
    static let speeds: [Float] = (8...22).map { Float($0) / 10 }

    /// The speed on offer nearest to `rate`.
    static func nearestSpeed(to rate: Float) -> Float {
        speeds.min { abs($0 - rate) < abs($1 - rate) } ?? 1
    }
    /// How much is listened to between two syncs, in seconds.
    var syncInterval: Double = 15
    /// How long a download waits for the server to open its session before it plays alone, and a
    /// stream for its audio before it asks the server about its session.
    var serverPatience: Duration = .seconds(3)

    /// A chapter's picture, decoded for the screen, and its link.
    struct ChapterArt {
        let start: Double
        let picture: PlatformImage?
        let link: URL?
    }

    /// What's loaded: titles for the screens, the item for its cover.
    struct Loaded: Equatable {
        let key: ProgressKey
        let title: String
        let author: String?
        /// The book, or the episode's show.
        let item: LibraryItem
        let episode: Episode?
        /// Playing downloaded files.
        var isLocal: Bool

        var isEpisode: Bool { key.episodeID != nil }
    }

    private(set) var loaded: Loaded?
    private(set) var timeline: Timeline?
    /// Whether the person wants it playing; the audio may still be buffering.
    private(set) var isPlaying = false
    /// Wanted playing, while AVPlayer has no audio to play (streaming over a slow connection).
    var isBuffering: Bool { isPlaying && isWaitingForAudio }
    private var isWaitingForAudio = false
    /// Wanted playing, while AVPlayer waits, or only says that it plays.
    private var isOutOfAudio: Bool { isPlaying && (avPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate || isSilent) }
    /// AVPlayer has none of the audio at its place. In a stream that was moved beyond what it had
    /// fetched, its clock can run on like that.
    private var isSilent: Bool { streamed != nil && avPlayer.currentItem?.isPlaybackBufferEmpty != false }
    /// The book or episode the latest play request is for, until it has loaded: the server
    /// may take a while to open its session, even for a download.
    private(set) var loadingKey: ProgressKey?
    var isLoading: Bool { loadingKey != nil }
    /// What the turning ring around play/pause shows: a play request or the audio on its way.
    var isAwaitingAudio: Bool { isLoading || isBuffering }
    private(set) var currentTime: Double = 0
    private(set) var rate: Float = Preferences.defaultRate
    private(set) var sleepTimer: SleepTimer = .off
    var errorMessage: String?

    var duration: Double { timeline?.duration ?? 0 }
    private var isAtEnd: Bool { isEnd(currentTime) }
    private func isEnd(_ time: Double) -> Bool { time >= duration - 0.5 }
    var currentChapter: Chapter? { timeline?.chapter(at: currentTime) }

    let queue: QueueStore
    let downloads: DownloadManager
    let outbox: ProgressOutbox
    private let shows: ShowSettingsStore
    /// The server's listening session; nil when playing a download offline.
    private var session: PlaybackSession?
    /// The session the audio comes from; nil when playing a download.
    private var streamed: PlaybackSession? { loaded?.isLocal == false ? session : nil }
    /// Looks for another way to the audio of a stream (see `recover`).
    private var recovery: Task<Void, Never>?
    /// Where the server, or the outbox in its place, last heard this item is; at first, where
    /// it started.
    private var reported: Double = 0
    private var trackURLs: [URL] = []
    /// The pictures and links of the chapters in the file being played, read from the file.
    private(set) var chapterArt: [ChapterArt] = []
    private let client: APIClient
    private let deviceID: String
    private var playTask: Task<Void, Never>?
    private var playRequest = 0
    private var interruptedWhilePlaying = false
    let avPlayer = AVQueuePlayer()
    private var trackOfItem: [ObjectIdentifier: Int] = [:]
    /// AVPlayer is on its way to `currentTime`, by the last of `seeks` it was sent on.
    private var isSeeking = false
    private var seeks = 0
    private var statusObservations: [NSKeyValueObservation] = []
    private var timeObserver: Any?
    private var waitingObservation: NSKeyValueObservation?
    private var lastTick: Date?
    private var listenedSinceSync: Double = 0
    private var syncTask: Task<Void, Never>?
    private var syncsUnderWay = 0
    /// The server's date for this item's progress as this player last left it: any other was
    /// given elsewhere. nil while unknown.
    private var settled: Double?
    /// Asks the server whether this item was listened to elsewhere (see `catchUp`).
    private var question: Task<Void, Never>?
    /// Where an end-of-chapter timer stops; nil when the chapter is the last one, whose end is
    /// the end of the episode or book (see `aimSleepTimer`).
    private var sleepAt: Double?
    private var sleepExtension = SleepExtension()
    /// Says a sentence to the listener; nothing where there is no speech (tests, the Mac).
    var announce: (String) async -> Void = { _ in }
    /// Called after an entry the server no longer has was dropped (the session clears the Inbox).
    var onDrop: (ProgressKey) -> Void = { _ in }
    /// Called after an entry was finished in the Queue: heard to its end, or marked as played
    /// there (the session queues what follows in a serial).
    var onFinish: (ProgressKey) -> Void = { _ in }
    #if os(iOS)
    private let announcer = Announcer()
    #endif
    /// Entries put in the Queue that the server may still call finished or removed. Until it has
    /// been told otherwise, a sync must not take them off the Queue for that.
    private(set) var reopening: Set<ProgressKey> = []
    private var nowPlayingChapterID: Int?
    private var nowPlayingSleepNote: String?
    /// Nil in tests: macOS may give the headphones to whatever says that it plays.
    private let nowPlaying: NowPlaying?

    init(client: APIClient, queue: QueueStore, downloads: DownloadManager, outbox: ProgressOutbox, shows: ShowSettingsStore, deviceID: String, nowPlaying: NowPlaying? = NowPlaying()) {
        self.client = client
        self.queue = queue
        self.downloads = downloads
        self.outbox = outbox
        self.shows = shows
        self.deviceID = deviceID
        self.nowPlaying = nowPlaying
        avPlayer.actionAtItemEnd = .advance
        #if os(iOS)
        announce = { [announcer] in await announcer.say($0) }
        #endif
        waitingObservation = avPlayer.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in self?.audioChanged() }
        }
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // The system can refuse or stop playback without being asked: another app holds the
        // audio, or the app may not play in the background. That is a pause, and shows as one.
        NotificationCenter.default.addObserver(forName: AVPlayer.rateDidChangeNotification, object: avPlayer, queue: .main) { [weak self] note in
            let reason = note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
            guard reason == .setRateFailed || reason == .appBackgrounded else { return }
            MainActor.assumeIsolated {
                guard let self, self.avPlayer.rate == 0 else { return }
                self.pause()
            }
        }
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let finished = (note.object as AnyObject?).map(ObjectIdentifier.init)
                let failed = name == AVPlayerItem.failedToPlayToEndTimeNotification
                let error = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? any Error)?.logDescription
                // How far into the file it got, and how long AVPlayer takes the file to be, for the log.
                let end = (note.object as? AVPlayerItem).map { (reached: $0.currentTime().seconds, length: $0.duration.seconds) }
                MainActor.assumeIsolated { self?.itemEnded(finished, failed: failed, end: end, error: error) }
            }
        }
        nowPlaying?.connect(self)
        observeAudioSession()
    }

    func isCurrent(_ item: LibraryItem, episode: Episode? = nil) -> Bool {
        currentKey == ProgressKey(itemID: item.id, episodeID: episode?.id)
    }

    // MARK: Controls

    var currentKey: ProgressKey? { loaded?.key }

    /// The Queue without what the player shows: what is loaded, or else the first entry.
    var upNext: [MediaEntry] {
        let shown = currentKey ?? queue.entries.first?.id
        return queue.entries.filter { $0.id != shown }
    }

    /// Starts `item` (or one of its episodes) where the person left off, at the top of the
    /// Queue; resumes it if it's already loaded. Requests run one after another, and one that
    /// was overtaken by a newer request before it started is dropped. `time` plays from there
    /// instead. `paused` loads it without starting.
    func play(_ item: LibraryItem, episode: Episode? = nil, from time: Double? = nil, paused: Bool = false) async {
        queue.moveToTop(item, episode: episode)
        await request(ProgressKey(itemID: item.id, episodeID: episode?.id)) { [self] in await begin(item, episode: episode, from: time, paused: paused) }
    }

    /// Runs `load` for `key` after the loads asked for before it, unless a newer request
    /// overtook it before it started. `key` shows as loading until the newest request is done.
    private func request(_ key: ProgressKey, _ load: @escaping @MainActor () async -> Void) async {
        playRequest += 1
        let request = playRequest
        let previous = playTask
        loadingKey = key
        let task = Task {
            await previous?.value
            guard request == playRequest else { return }
            await load()
            if request == playRequest { loadingKey = nil }
        }
        playTask = task
        await task.value
    }

    /// The Queue's first entry is the one in the player. After a reorder put another entry
    /// first, that one takes over: playing if something was playing, loaded and paused if it
    /// was paused. With nothing loaded, nothing starts.
    func followQueueOrder() async {
        guard let first = queue.entries.first, let currentKey, first.id != currentKey else { return }
        await play(first.item, episode: first.episode, paused: !isPlaying)
    }

    /// The Queue is what it is on the account's other devices now; `before` is what it was. What
    /// plays or is being loaded here goes on. What is paused leaves with its entry, or makes way
    /// for the one that is first now.
    func followQueue(from before: [ProgressKey]) {
        guard !isPlaying, !isLoading, let currentKey else { return }
        if before.contains(currentKey), !queue.contains(currentKey) {
            Task { await leave(currentKey) }
        } else if queue.entries.first?.id != before.first {
            Task { await followQueueOrder() }
        }
    }

    private func begin(_ item: LibraryItem, episode: Episode?, from time: Double? = nil, paused: Bool = false) async {
        if isCurrent(item, episode: episode) {
            if let time { move(to: time) }
            if !paused { resume() }
            return
        }
        let farewell = unload()
        errorMessage = nil
        let key = ProgressKey(itemID: item.id, episodeID: episode?.id)
        let local = downloads.localPlayback(for: key)
        // The server hears where the last item stopped and the listening done offline first, so
        // the session starts from the truth.
        let opening = Task { [client, outbox, deviceID] in
            await farewell?.value
            await outbox.flush(client: client, deviceID: deviceID)
            return try await client.startPlayback(itemID: item.id, episodeID: episode?.id, deviceID: deviceID)
        }
        do {
            // A session keeps the server up to date even for downloads; offline, or with a
            // server that doesn't answer, the download plays alone.
            let session = try await local == nil ? opening.value : answer(of: opening, within: serverPatience)
            if let local {
                timeline = Timeline(tracks: local.tracks, chapters: local.download.chapters, duration: local.download.duration)
                trackURLs = local.urls
            } else if let session {
                try await stream(from: session)
            }
            self.session = session
            outbox.beginSession(for: key)
            loaded = Loaded(
                key: key,
                title: session?.displayTitle ?? episode?.title ?? item.title,
                author: session?.displayAuthor ?? item.author,
                item: session?.libraryItem ?? item,
                episode: episode,
                isLocal: local != nil
            )
            if session != nil {
                syncTask = Task {
                    let date = await lastUpdate(of: key)
                    if currentKey == key { settled = date }
                }
            }
            let show = episode == nil ? nil : shows.settings(for: item.id)
            setRate(show?.speed ?? Preferences.defaultRate)
            // Listening that still couldn't be sent is newer than what the server has; with
            // no server at all, the last position this device knows.
            var start = resumePoint(outbox.pending[key]?.currentTime ?? session?.currentTime ?? outbox.startPosition(for: key) ?? 0)
            reported = start
            if let time { start = time }
            Logger.playback.notice("Playing \(key.logID, privacy: .public) from \(local != nil ? "the download" : "the server", privacy: .public) at \(Log.seconds(start), privacy: .public)")
            load(at: start)
            aimSleepTimer(at: currentTime) // a running sleep timer carries on into what was loaded
            if session == nil { catchUp() } // the server may know a newer position, and answer late
            if paused {
                updateNowPlaying()
            } else {
                proceed()
            }
            nowPlaying?.loadArtwork(for: loaded?.item, own: await downloads.episodeArtwork(for: key), client: client)
            loadChapterArt(for: key)
        } catch {
            // A 404 can also mean a book without audio, so the server is asked whether it is gone.
            if case CabsError.server(status: 404, _) = error, case .nothing? = try? await client.find(key) {
                await drop(key)
                return
            }
            Logger.playback.error("Couldn't play \(key.logID, privacy: .public): \(error.logDescription, privacy: .public)")
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Takes the audio from `session`. Direct play: one track per file. Transcode: one track, the
    /// server's HLS stream. A session without audio is closed again.
    private func stream(from session: PlaybackSession) async throws {
        guard !session.audioTracks.isEmpty else {
            try? await client.closeSession(session.id)
            throw CabsError.unsupportedAudioFormat
        }
        let timeline = Timeline(tracks: session.audioTracks, chapters: session.chapters, duration: session.duration)
        trackURLs = try timeline.tracks.map { try client.audioURL(session: session, track: $0) }
        self.timeline = timeline
    }

    /// Where to go on from `position`: at the very start, after the intro that the show's
    /// settings skip.
    private func resumePoint(_ position: Double) -> Double {
        guard position < 1, let key = currentKey, key.episodeID != nil else { return position }
        return min(shows.settings(for: key.itemID).skipIntro, max(duration - 1, 0))
    }

    /// Play, on something paused. It plays at once, and moves if it was listened to elsewhere.
    /// What was heard to its end goes back in the Queue.
    func resume() {
        if let loaded, !queue.contains(loaded.key) { queue.moveToTop(loaded.item, episode: loaded.episode) }
        catchUp()
        proceed()
    }

    private func proceed() {
        guard loaded != nil else { return }
        if trackOfItem.isEmpty {
            // After a failed load: fetch the audio again from where it stopped.
            load(at: currentTime)
            start()
            return
        }
        if isAtEnd {
            // Finished: start over rather than sit at the end, unless the server knows a newer place.
            let end = currentTime
            go(to: resumePoint(0))
            finishMove(from: end)
            start()
            return
        }
        if let kind = sleepExtension.playPressed() {
            // The sleep timer stopped it a moment ago and the listener is still there.
            extendSleepTimer(kind)
            Task {
                activateAudioSession()
                await announce("Sleep timer extended")
                if !isPlaying, loaded != nil { start() }
            }
            return
        }
        start()
    }

    private func extendSleepTimer(_ kind: SleepExtension.Kind) {
        switch kind {
        case .minutes(let minutes):
            sleepTimer = .until(Date().addingTimeInterval(Double(minutes) * 60), minutes: minutes)
        case .endOfChapter:
            // It stopped at the end of a chapter: the next one is meant.
            sleepTimer = .endOfChapter
            aimSleepTimer(at: currentTime + 1)
        }
    }

    /// Points an end-of-chapter timer at the end of the chapter at `time`. The last chapter ends
    /// where the episode or book does, and that end stops it (`itemEnded`), so the Queue still
    /// moves on to its next entry.
    private func aimSleepTimer(at time: Double) {
        guard case .endOfChapter = sleepTimer, let timeline, timeline.nextChapterStart(after: time) != nil else {
            sleepAt = nil
            return
        }
        sleepAt = timeline.chapter(at: time)?.end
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

    /// The picture and link of the chapter at `time`, if its file has any.
    func chapterArt(at time: Double) -> ChapterArt? {
        chapterArt.last { $0.start <= time + 0.5 }
    }

    /// One file holds the whole book or episode: its chapters are the ones listed, so what
    /// they carry can be matched by time. (A book in many files has a chapter per file.)
    private func loadChapterArt(for key: ProgressKey) {
        guard trackURLs.count == 1, let url = trackURLs.first else { return }
        Task {
            let extras = await ChapterExtra.read(from: url)
            guard currentKey == key else { return }
            chapterArt = extras.map { ChapterArt(start: $0.start, picture: $0.picture.flatMap(PlatformImage.init(data:)), link: $0.link) }
        }
    }

    func seek(to time: Double) async {
        await move(to: time)?.value
        updateNowPlaying()
    }

    /// One step of a drag on the scrubber: a seek that the log and the server hear of only once
    /// the whole drag is done (`finishMove`).
    func scrub(to time: Double) async {
        dropQuestion()
        await go(to: time)?.value
        updateNowPlaying()
    }

    /// A whole move, for those who can't wait until AVPlayer has got there.
    @discardableResult
    private func move(to time: Double) -> Task<Void, Never>? {
        dropQuestion()
        let start = currentTime, arrival = go(to: time)
        finishMove(from: start)
        return arrival
    }

    /// `time` is the place from now on. The task ends when AVPlayer has got there too, or gives up
    /// on the audio; as long as the server doesn't send any, that is never.
    @discardableResult
    private func go(to time: Double) -> Task<Void, Never>? {
        guard let timeline else { return nil }
        let target = timeline.clamp(time)
        let (track, offset) = timeline.locate(target)
        currentTime = target
        aimSleepTimer(at: target)
        guard !trackOfItem.isEmpty else { return nil } // the audio failed: Play fetches it from here
        if let current = avPlayer.currentItem, trackOfItem[ObjectIdentifier(current)] == track { return seek(toOffset: offset) }
        let arrival = load(at: target)
        if isPlaying { avPlayer.play() }
        return arrival
    }

    /// The listener has moved from `start` to where the player is now. While it plays, the next
    /// sync says so; paused, the server hears it at once.
    func finishMove(from start: Double) {
        guard loaded != nil else { return }
        Logger.playback.notice("Moved from \(Log.seconds(start), privacy: .public) to \(Log.seconds(self.currentTime), privacy: .public)")
        if !isPlaying { sync() }
    }

    func setRate(_ rate: Float) {
        self.rate = rate
        avPlayer.defaultRate = rate // the rate `play()` starts at
        if isPlaying { avPlayer.rate = rate }
        updateNowPlaying()
    }

    /// The speed chosen in the player: remembered for this podcast if it has its own speed,
    /// otherwise as the default speed.
    func chooseRate(_ rate: Float) {
        let rate = Self.nearestSpeed(to: rate)
        guard rate != self.rate else { return }
        if let key = loaded?.key, key.episodeID != nil, shows.settings(for: key.itemID).speed != nil {
            shows.update(key.itemID) { $0.speed = rate }
        } else {
            UserDefaults.standard.set(Double(rate), forKey: Preferences.defaultRateKey)
        }
        setRate(rate)
    }

    func setSleepTimer(_ timer: SleepTimer) {
        sleepExtension.forget()
        sleepTimer = timer
        aimSleepTimer(at: currentTime)
        updateNowPlaying()
    }

    /// Takes an entry off the Queue for good. What is in progress is in the Queue, so if it is
    /// the one loaded here it stops, and the server is told to drop it from what's in progress;
    /// otherwise the next sync would bring it back. If the server can't be reached, that sync
    /// tells it.
    @discardableResult
    func removeFromQueue(_ key: ProgressKey) -> Task<Void, Never> {
        queue.remove(key)
        return Task {
            if currentKey == key { await stop() }
            guard let progress = try? await client.mediaProgress()[key], progress.isInProgress, !queue.contains(key) else { return }
            try? await client.removeFromContinueListening(progressID: progress.id)
        }
    }

    /// Drops an entry the server no longer has: it stops if it is the one loaded here, and leaves
    /// the Queue, and with it the device.
    func drop(_ key: ProgressKey) async {
        Logger.playback.notice("Dropped \(key.logID, privacy: .public): the server no longer has it")
        if currentKey == key { await stop() }
        reopening.remove(key)
        queue.remove(key)
        onDrop(key)
    }

    /// Takes over what the server now says about what is loaded: titles, cover, chapters.
    func update(_ details: [ProgressKey: MediaDetails]) {
        guard let loaded, let timeline, let details = details[loaded.key] else { return }
        let entry = details.entry
        let updated = Loaded(key: loaded.key, title: entry.title, author: entry.item.author, item: entry.item, episode: entry.episode, isLocal: loaded.isLocal)
        let chapters = details.chapters(forFiles: timeline.tracks.map(\.duration)) ?? timeline.chapters
        guard updated != loaded || chapters != timeline.chapters else { return }
        self.loaded = updated
        if chapters != timeline.chapters {
            self.timeline = Timeline(tracks: timeline.tracks, chapters: chapters, duration: timeline.duration)
            aimSleepTimer(at: currentTime)
        }
        updateNowPlaying()
    }

    /// Marks an entry as played: it stops if it is the one loaded here, the server is told it is
    /// finished, and finished entries leave the Queue. If the server can't be reached, it only
    /// leaves the Queue. `inQueue`: marked on the Queue's screen, which finishes it there.
    @discardableResult
    func markPlayed(_ key: ProgressKey, inQueue: Bool = false) -> Task<Void, Never> {
        queue.remove(key)
        if inQueue { onFinish(key) }
        return Task {
            if currentKey == key { await stop() }
            guard (try? await client.markFinished(key)) != nil else { return }
            outbox.note(key, currentTime: nil)
        }
    }

    /// Puts an entry in the Queue. If it was put away before, the server is told that it is in
    /// progress again. One heard to the end then starts over.
    @discardableResult
    func enqueue(_ entry: MediaEntry, at position: QueueStore.Position) -> Task<Void, Never> {
        queue.add(entry.item, episode: entry.episode, at: position, playing: currentKey)
        reopening.insert(entry.id)
        return Task { await reopenQueued() }
    }

    /// Tells the server about entries queued again. If it can't be reached they wait for the
    /// next sync.
    func reopenQueued() async {
        for key in reopening {
            guard (try? await client.reopen(key)) != nil else { continue }
            reopening.remove(key)
            if outbox.finished.contains(key) { outbox.note(key, currentTime: 0) }
        }
    }

    /// Stops and closes the session (sign-out, or the player going away). Nothing is left to
    /// sleep after, so the sleep timer goes too.
    func stop() async {
        let farewell = unload()
        sleepTimer = .off
        sleepAt = nil
        nowPlaying?.clear()
        await farewell?.value
        await outbox.flush(client: client, deviceID: deviceID)
    }

    // MARK: Engine

    private func start() {
        guard loaded != nil else { return }
        // A timer that ran out during a pause must not stop playback again right away.
        if case .until(let date, _) = sleepTimer, date <= Date() { sleepTimer = .off }
        activateAudioSession()
        avPlayer.play()
        isPlaying = true
        lastTick = nil
        updateNowPlaying()
    }

    /// Takes every file off AVPlayer's queue. One still being fetched from a server that doesn't
    /// answer would keep the player waiting, even for the files that take its place.
    private func emptyQueue() {
        for item in avPlayer.items() {
            item.cancelPendingSeeks()
            item.asset.cancelLoading()
        }
        avPlayer.removeAllItems()
        trackOfItem = [:]
        statusObservations = []
        isSeeking = false
    }

    /// Queues the files from the one holding `time` to the end, and sends AVPlayer to `time`. The
    /// task ends as that of `go` does.
    @discardableResult
    private func load(at time: Double) -> Task<Void, Never>? {
        adoptDownload()
        guard let timeline, trackURLs.count == timeline.tracks.count else { return nil }
        emptyQueue()
        let (first, offset) = timeline.locate(time)
        for position in first..<timeline.tracks.count {
            let item = AVPlayerItem(url: trackURLs[position])
            let id = ObjectIdentifier(item)
            trackOfItem[id] = position
            // An item that can't be loaded fails, and the queue then drops it without a word.
            statusObservations.append(item.observe(\.status) { [weak self] item, _ in
                guard item.status == .failed else { return }
                item.cancelPendingSeeks() // AVPlayer doesn't answer them by itself
                let error = item.error?.logDescription
                Task { @MainActor in self?.itemEnded(id, failed: true, error: error) }
            })
            avPlayer.insert(item, after: nil)
        }
        currentTime = timeline.clamp(time)
        return offset > 0 ? seek(toOffset: offset) : nil
    }

    /// Sends AVPlayer to `offset` in its current file. The time AVPlayer gives until it is there,
    /// often 0, is not the place (`tick`).
    private func seek(toOffset offset: Double) -> Task<Void, Never> {
        seeks += 1
        isSeeking = true
        let (answer, continuation) = AsyncStream<Never>.makeStream()
        avPlayer.seek(to: CMTime(seconds: offset, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { _ in continuation.finish() }
        return Task { [seeks] in
            for await _ in answer {}
            if seeks == self.seeks { isSeeking = false }
        }
    }

    /// What was loaded as a stream, before its download had arrived, has it by now.
    private var hasDownloadToMoveTo: Bool {
        guard let loaded, !loaded.isLocal else { return false }
        return downloads.localPlayback(for: loaded.key) != nil
    }

    /// Gets a stream going again that has to wait for its audio, or `failed`: from the download, if
    /// there is one by now, or else from the server.
    private func recover(failed: Bool) {
        guard failed || recovery == nil else { return }
        recovery?.cancel()
        recovery = Task {
            if failed, !hasDownloadToMoveTo, let session = streamed {
                let isThere = try? await client.hasSession(session.id)
                guard !Task.isCancelled else { return }
                if isThere == false { await replace(session) }
                if isThere == true, trackOfItem.isEmpty { giveUp() }
            }
            await waitForAudio()
            guard !Task.isCancelled else { return }
            recovery = nil
            if hasDownloadToMoveTo { reload() }
        }
    }

    /// Asks the server about the session for as long as the audio is late. The server forgets its
    /// sessions when it restarts, and drops one that wasn't used for 36 hours. AVPlayer doesn't
    /// notice; and when it can't reach the server, it tries once more half a minute later, or runs
    /// on in silence. So the audio is fetched again as soon as the server answers. If the server was
    /// away only for a moment, AVPlayer may have given up as well: then nothing more of a file that
    /// it had opened has come after that half minute.
    private func waitForAudio() async {
        var fetched: [NSValue] = [], quiet = 0
        while !hasDownloadToMoveTo, (try? await Task.sleep(for: serverPatience)) != nil, isBuffering, let session = streamed {
            let isThere = try? await client.hasSession(session.id)
            guard !Task.isCancelled, isBuffering else { continue }
            let before = fetched
            fetched = avPlayer.currentItem?.loadedTimeRanges ?? []
            quiet = fetched.isEmpty || fetched != before ? 0 : quiet + 1
            switch isThere {
            case nil: emptyQueue()
            case false: await replace(session)
            default: if trackOfItem.isEmpty || quiet > 10 { reload() } else { continue }
            }
            quiet = 0
        }
    }

    /// Opens a new session for the stream in place of `old`, and goes on in it.
    private func replace(_ old: PlaybackSession) async {
        while isLoading { await playTask?.value } // it may be something else that loads
        guard streamed?.id == old.id, let key = currentKey else { return }
        await request(key) { [self] in
            sync() // the server hears the place first: it converts from there
            await syncTask?.value
            do {
                let new = try await client.startPlayback(itemID: key.itemID, episodeID: key.episodeID, deviceID: deviceID)
                guard streamed?.id == old.id else {
                    try? await client.closeSession(new.id)
                    return
                }
                try await stream(from: new)
                session = new
                Logger.playback.notice("The server no longer had the session of \(key.logID, privacy: .public): on in a new one at \(Log.seconds(self.currentTime), privacy: .public)")
                reload()
            } catch {
                Logger.playback.error("No new session for \(key.logID, privacy: .public): \(error.logDescription, privacy: .public)")
                if streamed?.id == old.id { giveUp() }
            }
        }
    }

    /// Fetches the audio again, from where the player is.
    private func reload() {
        load(at: currentTime)
        if isPlaying { avPlayer.play() }
    }

    /// Stops without audio. Pressing Play fetches it again.
    private func giveUp() {
        pause()
        emptyQueue()
        errorMessage = "Playback stopped: the server didn't send the audio. Try again."
    }

    /// From its download on, the audio needs no server. The session stays, and keeps the
    /// server up to date.
    private func adoptDownload() {
        guard hasDownloadToMoveTo, let key = currentKey, let local = downloads.localPlayback(for: key) else { return }
        timeline = Timeline(tracks: local.tracks, chapters: local.download.chapters, duration: local.download.duration)
        trackURLs = local.urls
        loaded?.isLocal = true
        Logger.playback.notice("Moved \(key.logID, privacy: .public) from the server to the download at \(Log.seconds(self.currentTime), privacy: .public)")
    }

    /// AVPlayer started or stopped, ran out of audio or got some again.
    private func audioChanged() {
        isWaitingForAudio = isOutOfAudio
        countListening()
        if isWaitingForAudio { recover(failed: false) } else { updateNowPlaying() }
    }

    private func tick() {
        guard let timeline, let current = avPlayer.currentItem, let track = trackOfItem[ObjectIdentifier(current)] else { return }
        if isWaitingForAudio != isOutOfAudio { audioChanged() }
        let seconds = current.currentTime().seconds
        if seconds.isFinite, !isSeeking, !isSilent {
            currentTime = timeline.clamp(timeline.tracks[track].startOffset + seconds)
        }
        if current.status == .failed {
            itemEnded(ObjectIdentifier(current), failed: true, error: current.error?.logDescription)
            return
        }
        // Pauses from outside (calls, unplugged headphones) arrive as audio session
        // notifications; the player's own status also reads paused between two files.
        countListening()
        if listenedSinceSync >= syncInterval {
            dropQuestion() // no answer by now: what is heard here counts
            // Through a session, the next sync waits until the last is done, and then has it all.
            if session == nil || syncsUnderWay == 0 { sync() }
        }
        checkSleepTimer()
        if currentChapter?.id != nowPlayingChapterID || sleepNote != nowPlayingSleepNote { updateNowPlaying() }
    }

    /// `end` is where AVPlayer was in the file when it said the file ended, and the file's length as
    /// AVPlayer knows it; `error` is what AVFoundation said about a failure, for the log.
    private func itemEnded(_ id: ObjectIdentifier?, failed: Bool, end: (reached: Double, length: Double)? = nil, error: String? = nil) {
        guard let id, let position = trackOfItem[id], let timeline else { return }
        let at = end.map { " at \(Log.seconds($0.reached)) of AVPlayer's \(Log.seconds($0.length)) and the server's \(Log.seconds(timeline.tracks[position].duration))" } ?? ""
        if failed {
            Logger.playback.error("File \(position) of \(self.currentKey?.logID ?? "", privacy: .public) failed\(at, privacy: .public): \(error ?? "no reason given", privacy: .public)")
            emptyQueue() // or AVPlayer goes on with the next file
            if streamed == nil { giveUp() } else { recover(failed: true) }
            return
        }
        let track = timeline.tracks[position], length = min(track.duration, end?.length ?? .infinity)
        if isSilent, currentTime < track.startOffset + length - 0.5 {
            // Only AVPlayer's clock ran on to the end. What comes after the place is still to be heard.
            Logger.playback.notice("File \(position) of \(self.currentKey?.logID ?? "", privacy: .public) went on to its end\(at, privacy: .public) without sound: on from \(Log.seconds(self.currentTime), privacy: .public)")
            emptyQueue()
            audioChanged()
            return
        }
        Logger.playback.notice("File \(position) of \(self.currentKey?.logID ?? "", privacy: .public) ended\(at, privacy: .public), \(self.loaded?.isLocal == true ? "from the download" : "streamed", privacy: .public)")
        guard position == timeline.tracks.count - 1 else { return } // AVQueuePlayer moves to the next file by itself
        // Its queue has run out, but it keeps its rate and would play whatever is loaded next.
        avPlayer.pause()
        countListening()
        currentTime = timeline.duration
        isPlaying = false
        lastTick = nil
        dropQuestion()
        sync()
        // The end is also the end of the last chapter.
        let slept = sleepTimerRanOut(atEnd: true)
        updateNowPlaying()
        // Finished: off the Queue, and on to what's next. With nothing there it stays in the player
        // and on the device, to be played again. A download still under way stops.
        if let finished = currentKey {
            queue.remove(finished)
            if downloads.localPlayback(for: finished) == nil { downloads.delete(finished) }
            onFinish(finished)
        }
        guard let next = queue.entries.first else { return }
        Task {
            await request(next.id) { [self] in
                await begin(next.item, episode: next.episode, paused: true)
                guard currentKey == next.id else { return } // it couldn't be loaded
                // The sleep timer runs on into it, unless it has run out by now.
                if let kind = slept ?? sleepTimerRanOut() {
                    sleepExtension.timerStopped(kind)
                } else {
                    proceed()
                }
            }
        }
    }

    private func checkSleepTimer() {
        guard let kind = sleepTimerRanOut() else { return }
        pause()
        sleepExtension.timerStopped(kind)
    }

    /// Turns the sleep timer off if it has run out, and says which one it was. `atEnd`: the
    /// episode or book has played to its end, which ends its last chapter too.
    private func sleepTimerRanOut(atEnd: Bool = false) -> SleepExtension.Kind? {
        switch sleepTimer {
        case .until(let date, let minutes) where Date() >= date:
            sleepTimer = .off
            return .minutes(minutes)
        case .endOfChapter where atEnd || currentTime >= (sleepAt ?? .infinity) - 0.25:
            sleepTimer = .off
            sleepAt = nil
            return .endOfChapter
        default:
            return nil
        }
    }

    /// Adds the wall-clock time since the last tick, which is what the server counts as listened.
    /// The time spent waiting for audio isn't.
    private func countListening() {
        let now = Date()
        if isPlaying, let lastTick {
            listenedSinceSync += min(now.timeIntervalSince(lastTick), 5)
        }
        let isMoving = (avPlayer.currentItem?.timebase?.rate ?? 0) > 0 && !isSilent
        lastTick = isPlaying && isMoving ? now : nil
    }

    /// What the server hasn't heard yet about what is loaded.
    private struct News {
        let key: ProgressKey
        let title: String
        let startTime: Double
        let currentTime: Double
        let duration: Double
        let listened: Double
    }

    /// The listening and the move since the server last heard, which then count as said. nil if
    /// there were none, and as long as it isn't known whether the place here is an old one.
    private func takeNews() -> News? {
        guard question == nil, let loaded, listenedSinceSync > 0 || abs(currentTime - reported) > 1 else { return nil }
        let news = News(key: loaded.key, title: loaded.title, startTime: reported, currentTime: currentTime, duration: duration, listened: listenedSinceSync)
        listenedSinceSync = 0
        reported = currentTime
        settled = nil // it changes with this
        return news
    }

    /// Sends the position and the time listened since the last sync. Syncs run one after
    /// another, so an older position never lands after a newer one. What can't be sent through a
    /// session (there is none, no connection, or the server no longer has it) goes into the
    /// outbox, which is sent if there is a connection.
    private func sync() {
        guard let loaded else { return }
        outbox.note(loaded.key, currentTime: isAtEnd ? nil : currentTime)
        guard let news = takeNews() else { return }
        if session == nil { keepForLater(news) }
        let previous = syncTask
        syncsUnderWay += 1
        syncTask = Task { [session] in
            var date: Double?
            if await tell(news, through: session, after: previous), currentKey == news.key, !isPlaying {
                date = await lastUpdate(of: news.key)
            }
            if currentKey == news.key { settled = date }
            syncsUnderWay -= 1
        }
    }

    /// Whether the server knows the news now.
    private func tell(_ news: News, through session: PlaybackSession?, after previous: Task<Void, Never>?) async -> Bool {
        if let session {
            await previous?.value
            do {
                try await client.syncSession(session.id, currentTime: news.currentTime, timeListened: news.listened, duration: news.duration)
                return true
            } catch {
                keepForLater(news)
                if case CabsError.network = error { return false }
            }
        }
        await outbox.flush(client: client, deviceID: deviceID)
        return outbox.pending[news.key] == nil
    }

    private func keepForLater(_ news: News) {
        outbox.record(news.key, title: news.title, startTime: news.startTime, currentTime: news.currentTime, duration: news.duration, listened: news.listened)
    }

    /// Unloads what is loaded, at once. Its session is closed afterwards, behind the syncs still
    /// on their way; the task ends once the server knows where it stopped, or the outbox does.
    /// With nothing new since the last sync no place is sent: the server may have a newer one.
    private func unload() -> Task<Void, Never>? {
        guard let loaded else { return nil }
        if isPlaying {
            avPlayer.pause()
            countListening()
            isPlaying = false
        }
        outbox.note(loaded.key, currentTime: isAtEnd ? nil : currentTime)
        let news = takeNews()
        dropQuestion()
        recovery?.cancel()
        recovery = nil
        listenedSinceSync = 0
        let client = self.client, session = self.session, syncs = syncTask
        emptyQueue()
        trackURLs = []
        chapterArt = []
        sleepExtension.forget()
        syncTask = nil
        settled = nil
        self.session = nil
        self.loaded = nil
        timeline = nil
        if !queue.contains(loaded.key) { downloads.delete(loaded.key) } // only what is in the Queue stays on the device
        guard let session else {
            if let news { keepForLater(news) }
            return nil
        }
        return Task {
            await syncs?.value
            guard let news else {
                try? await client.closeSession(session.id)
                return
            }
            do {
                try await client.closeSession(session.id, currentTime: news.currentTime, timeListened: news.listened, duration: news.duration)
            } catch {
                keepForLater(news)
            }
        }
    }

    // MARK: Listened to elsewhere

    /// Asks the server whether what is paused here, or starts without having heard from it, was
    /// listened to elsewhere since this device last knew, and follows: to the place reached
    /// there, or, if it was finished or removed there, off the Queue. Until the answer is there
    /// the server hears nothing from here, so an old place never takes a newer one's.
    @discardableResult
    func catchUp() -> Task<Void, Never>? {
        guard question == nil, !isPlaying, let key = currentKey else { return question }
        sync() // a move not reported yet comes first
        let syncs = syncTask
        question = Task {
            await syncs?.value
            // So does listening kept for later: the server decides which is newer.
            await outbox.flush(client: client, deviceID: deviceID)
            let progress = try? await client.mediaProgress(of: key)
            guard !Task.isCancelled else { return }
            question = nil
            if let progress, outbox.pending[key] == nil { await follow(progress) }
            if !isPlaying { sync() }
        }
        return question
    }

    /// Gives up on the answer: the listener has moved, or listened on, so the place here counts.
    private func dropQuestion() {
        question?.cancel()
        question = nil
    }

    /// Without the server's date for what this player knows, the place tells whether there is
    /// news. Something finished starts over, so one that starts from the beginning here is no news.
    private func follow(_ progress: MediaProgress) async {
        guard let timeline else { return }
        let place = timeline.clamp(resumePoint(progress.resumeTime))
        let isNews = if let settled, let date = progress.lastUpdate { date != settled } else {
            abs(place - reported) > 1 && abs(progress.currentTime - reported) > 1
        }
        settled = progress.lastUpdate
        // Finished here too, it stays in the player, where Play starts it over.
        guard isNews, !(progress.isFinished && isEnd(reported)) else { return }
        // Removed, it stays while it plays: listening puts it back in progress.
        if progress.isFinished || progress.isPutAway && !isPlaying { return await leave(progress.key) }
        reported = place
        guard abs(place - currentTime) > 1 else { return }
        Logger.playback.notice("Listened to elsewhere: from \(Log.seconds(self.currentTime), privacy: .public) to \(Log.seconds(place), privacy: .public)")
        go(to: place)
        updateNowPlaying()
    }

    /// Put away elsewhere: nothing more is said about it from here, and it leaves the Queue and
    /// the device. If Play was pressed, that goes to the next entry.
    private func leave(_ key: ProgressKey) async {
        Logger.playback.notice("Put away elsewhere: \(key.logID, privacy: .public)")
        let wasPlaying = isPlaying
        avPlayer.pause()
        isPlaying = false
        listenedSinceSync = 0
        reported = currentTime
        queue.remove(key)
        if wasPlaying, let next = queue.entries.first {
            Task { await play(next.item, episode: next.episode) }
        } else {
            await stop()
        }
    }

    /// When the server last changed the progress on `key`, by its own clock; 0 if there is none
    /// yet, nil if it can't be asked.
    private func lastUpdate(of key: ProgressKey) async -> Double? {
        do {
            return try await client.mediaProgress(of: key)?.lastUpdate ?? 0
        } catch {
            return nil
        }
    }

    /// The session `opening` comes to, or nil if the server can't be reached or takes longer
    /// than `limit`. `opening` is then cancelled, so its requests fail as any the network drops.
    private func answer(of opening: Task<PlaybackSession, any Error>, within limit: Duration) async throws -> PlaybackSession? {
        let (answers, continuation) = AsyncStream<Result<PlaybackSession, any Error>?>.makeStream()
        Task { continuation.yield(await opening.result) }
        let patience = Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            continuation.yield(nil)
        }
        defer { patience.cancel() }
        var first = answers.makeAsyncIterator()
        guard case .some(.some(let result)) = await first.next() else {
            opening.cancel()
            Logger.playback.notice("The server didn't answer in \(limit, privacy: .public): the download plays alone")
            return nil
        }
        do {
            return try result.get()
        } catch CabsError.network {
            return nil
        }
    }

    /// The sleep timer as the lock screen shows it now.
    var sleepNote: String? { sleepTimer.note(at: Date()) }

    private func updateNowPlaying() {
        nowPlayingChapterID = currentChapter?.id
        nowPlayingSleepNote = sleepNote
        nowPlaying?.update(from: self)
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

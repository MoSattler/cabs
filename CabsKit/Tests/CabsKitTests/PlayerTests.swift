import Foundation
import Testing
@testable import CabsKit

@Suite struct TimelineTests {
    /// Pride and Prejudice from the dev server: three 45 s files, one chapter each.
    let timeline: Timeline = {
        let tracks = [90.0, 0, 45].enumerated().map { AudioTrack(index: $0.offset + 1, startOffset: $0.element, duration: 45, mimeType: "audio/mpeg") }
        let chapters = [0.0, 45, 90].enumerated().map { Chapter(id: $0.offset, start: $0.element, end: $0.element + 45, title: "Chapter \($0.offset + 1)") }
        return Timeline(tracks: tracks, chapters: chapters, duration: 135)
    }()

    @Test func locatesFileAndOffset() {
        #expect(timeline.tracks.map(\.startOffset) == [0, 45, 90])
        #expect(timeline.locate(0) == (0, 0))
        #expect(timeline.locate(44.9).track == 0)
        #expect(timeline.locate(45) == (1, 0))
        #expect(timeline.locate(100) == (2, 10))
        #expect(timeline.locate(500) == (2, 45))
        #expect(timeline.locate(-3) == (0, 0))
    }

    @Test func chapters() {
        #expect(timeline.chapter(at: 50)?.title == "Chapter 2")
        #expect(timeline.chapterNumber(at: 50) == 2)
        #expect(timeline.nextChapterStart(after: 50) == 90)
        #expect(timeline.nextChapterStart(after: 100) == nil)
        #expect(timeline.previousChapterStart(before: 60) == 45)
        #expect(timeline.previousChapterStart(before: 46) == 0)
        #expect(timeline.previousChapterStart(before: 1) == 0)
    }
}

@Suite struct PlaybackEndpointTests {
    @Test func sessionDecodes() throws {
        let session = try Fixture.decode(PlaybackSession.self, "play-session")
        #expect(session.isDirectPlay)
        #expect(session.displayTitle == "Pride and Prejudice")
        #expect(session.currentTime == 60)
        #expect(session.audioTracks.map(\.startOffset) == [0, 45, 90])
        #expect(session.chapters.count == 3)
        #expect(session.libraryItem?.hasCover == true)
    }

    @Test func startPlaybackDescribesDeviceAndFormats() async throws {
        let server = StubServer { _ in (200, try Fixture.data("play-session")) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)

        let session = try await client.startPlayback(itemID: "item1", episodeID: "ep1", deviceID: "device-1")

        let request = try #require(server.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/api/items/item1/play/ep1")
        let body = try #require(request.jsonBody)
        #expect((body["deviceInfo"] as? [String: Any])?["deviceId"] as? String == "device-1")
        #expect((body["supportedMimeTypes"] as? [String])?.contains("audio/mpeg") == true)
        #expect(body["mediaPlayer"] as? String == "AVPlayer")
        #expect(try client.audioURL(session: session, track: session.audioTracks[1]).absoluteString == "https://abs.test/public/session/\(session.id)/track/2")
    }

    @Test func transcodedSessionsPlayTheServersOwnAddress() throws {
        // A session the server converts: one track whose contentUrl is the HLS playlist.
        let json = #"{"id":"s9","libraryItemId":"i1","episodeId":null,"displayTitle":"T","displayAuthor":null,"duration":60,"currentTime":0,"chapters":[],"playMethod":2,"audioTracks":[{"index":1,"startOffset":0,"duration":60,"mimeType":"application/vnd.apple.mpegurl","contentUrl":"/hls/s9/output.m3u8"}]}"#
        let session = try JSONDecoder().decode(PlaybackSession.self, from: Data(json.utf8))
        let server = StubServer { _ in (200, Data()) }
        var credentials = server.credentials()
        credentials.serverURL = URL(string: "https://abs.test/audiobookshelf")!
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(), transport: server.transport)
        #expect(try client.audioURL(session: session, track: session.audioTracks[0]).absoluteString == "https://abs.test/audiobookshelf/hls/s9/output.m3u8")
    }

    @Test func syncSendsPositionAndListenedTime() async throws {
        let server = StubServer { _ in (200, Data("OK".utf8)) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)

        try await client.syncSession("s1", currentTime: 70.5, timeListened: 15, duration: 135)

        #expect(server.requests[0].url?.path() == "/api/session/s1/sync")
        #expect(server.requests[0].jsonBody?["currentTime"] as? Double == 70.5)
        #expect(server.requests[0].jsonBody?["timeListened"] as? Double == 15)
    }

    /// "Optionally provide sync data": without any, the server keeps the position it has.
    @Test func closingWithNothingToReportSendsNoPosition() async throws {
        let server = StubServer { _ in (200, Data("OK".utf8)) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)

        try await client.closeSession("s1")

        #expect(server.requests[0].url?.path() == "/api/session/s1/close")
        #expect(server.requests[0].httpMethod == "POST")
        #expect(server.requests[0].httpBody == nil)
    }

    /// A proxy may say that it can't reach the server, or refuse the question. Neither means that
    /// the session is gone, and the second not even that the server is out of reach.
    @Test(arguments: [(200, true), (404, false), (405, true), (502, nil)] as [(Int, Bool?)])
    func onlyA404SaysThatASessionIsGone(status: Int, isThere: Bool?) async throws {
        let server = StubServer { _ in (status, Data()) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)

        #expect((try? await client.hasSession("s1")) == isThere)
        #expect(server.requests[0].url?.path() == "/api/session/s1")
        #expect(server.requests[0].httpMethod == "HEAD")
    }
}

extension LiveServerTests {
    /// Real audio from the dev server, muted: resume point, crossing into the next file,
    /// speed, seeking back across files, chapter skip, and progress saved on the server.
    @MainActor
    @Test func playsBookAcrossFiles() async throws {
        let client = try await liveClient()
        let pride = try await liveItem("Pride and Prejudice", client)
        try await client.setProgress(itemID: pride.id, currentTime: 43, duration: 135)

        let player = Player.forTests(client)
        player.avPlayer.isMuted = true
        await player.play(pride)
        #expect(player.errorMessage == nil)
        #expect(player.isPlaying)
        #expect(abs(player.currentTime - 43) < 1)
        #expect(player.currentChapter?.title == "Chapter 1")

        for _ in 0..<40 where player.currentTime <= 45.5 { // up to 10 s, however busy the machine is
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(player.currentTime > 45.5, "did not cross into the second file")
        #expect(player.currentChapter?.title == "Chapter 2")

        player.setRate(2)
        let before = player.currentTime
        try await Task.sleep(for: .seconds(2))
        #expect(player.currentTime - before > 3, "2× speed")
        player.setRate(1)

        player.pause()
        let paused = player.currentTime
        try await Task.sleep(for: .seconds(1))
        let saved = try #require(try await client.mediaProgress()[ProgressKey(itemID: pride.id)])
        #expect(abs(saved.currentTime - paused) < 1, "server has \(saved.currentTime), player \(paused)")

        await player.seek(to: 10)
        player.resume()
        try await Task.sleep(for: .seconds(1.5))
        #expect((10.5...13).contains(player.currentTime), "after seeking back across files: \(player.currentTime)")

        await player.nextChapter()
        #expect(abs(player.currentTime - 45) < 1)

        await player.stop()
        #expect(player.loaded == nil)
    }

    /// The server closes a session, as it does with all of them when it restarts: here because the
    /// same device opens another. What was streamed in it goes on in a new one.
    @MainActor
    @Test func playsOnAfterTheServerClosedTheSession() async throws {
        let client = try await liveClient()
        let pride = try await liveItem("Pride and Prejudice", client), other = try await liveItem("Moby-Dick", client)
        try await client.setProgress(itemID: pride.id, currentTime: 10, duration: 135)
        let player = Player.forTests(client)
        await player.play(pride)
        let session = try await client.startPlayback(itemID: other.id, episodeID: nil, deviceID: "cabs-tests")
        #expect(try await client.hasSession(session.id))

        await player.seek(to: 100)
        for _ in 0..<40 where player.currentTime < 100.5 { try await Task.sleep(for: .milliseconds(250)) }
        #expect((100.5...110).contains(player.currentTime), "goes on from there: \(player.currentTime)")
        #expect(player.isPlaying)
        #expect(player.errorMessage == nil)
        #expect(try await !client.hasSession(session.id), "the new session closed the other one")

        await player.stop()
        let saved = try #require(try await client.mediaProgress()[ProgressKey(itemID: pride.id)])
        #expect((100.5...110).contains(saved.currentTime), "server has \(saved.currentTime)")
    }

    /// Tapping a chapter on the book's page: loaded there rather than where the listener left
    /// off, and moved there, playing, once the book is loaded.
    @MainActor
    @Test func playsBookFromAChapter() async throws {
        let client = try await liveClient()
        let pride = try await liveItem("Pride and Prejudice", client)
        try await client.setProgress(itemID: pride.id, currentTime: 10, duration: 135)

        let player = Player.forTests(client)
        player.avPlayer.isMuted = true
        await player.play(pride, from: 90)
        #expect(player.errorMessage == nil)
        #expect(player.isPlaying)
        #expect(abs(player.currentTime - 90) < 1)
        #expect(player.currentChapter?.title == "Chapter 3")

        player.pause()
        await player.play(pride, from: 45)
        #expect(player.isPlaying)
        #expect(abs(player.currentTime - 45) < 1)
        #expect(player.currentChapter?.title == "Chapter 2")

        await player.stop()
        let saved = try #require(try await client.mediaProgress()[ProgressKey(itemID: pride.id)])
        #expect(abs(saved.currentTime - 45) < 2, "server has \(saved.currentTime)")
    }

    @MainActor
    @Test func playsEpisode() async throws {
        let client = try await liveClient()
        let libraries = try await client.libraries()
        let podcasts = try #require(libraries.first { $0.mediaType == .podcast })
        let show = try #require(try await client.items(in: podcasts.id, page: 0, limit: 50).results.first { $0.title == "Field Notes Radio" })
        let episode = try #require(try await client.item(show.id).media.episodes?.max { ($0.publishedAt ?? 0) < ($1.publishedAt ?? 0) })

        let player = Player.forTests(client)
        player.avPlayer.isMuted = true
        await player.play(show, episode: episode)
        #expect(player.loaded?.key.episodeID == episode.id)
        #expect(player.loaded?.title == episode.title)
        try await Task.sleep(for: .seconds(2))
        #expect(player.currentTime > 1)
        await player.stop()

        let saved = try await client.mediaProgress()[ProgressKey(itemID: show.id, episodeID: episode.id)]
        #expect((saved?.currentTime ?? 0) > 1)
    }

    /// A format Cabs has the server convert (Opus in Ogg) plays as the server's HLS stream.
    ///
    /// Known server behaviour: it answers 404 for a piece of the stream it hasn't converted yet,
    /// and AVPlayer then fails the item instead of asking again. Depending on timing the first
    /// attempt can therefore fail; the player reports it and pressing play again works.
    @MainActor
    @Test func playsConvertedStream() async throws {
        let client = try await liveClient()
        let opus = try await liveItem("The Time Machine", client)
        try await client.setProgress(itemID: opus.id, currentTime: 20, duration: 60)

        let player = Player.forTests(client)
        await player.play(opus)
        #expect(player.timeline?.tracks.count == 1)
        #expect(abs(player.duration - 60) < 1)
        #expect(abs(player.currentTime - 20) < 1, "resumes where the server says")

        for _ in 0..<40 where player.currentTime < 21.5 && player.errorMessage == nil { try await Task.sleep(for: .milliseconds(250)) }
        withKnownIssue("The server answered 404 for audio it hadn't converted yet", isIntermittent: true) {
            #expect(player.errorMessage == nil)
        }
        if player.errorMessage != nil {
            // Never silently stuck: it stopped, said so, and playing again picks up at the same place.
            #expect(!player.isPlaying)
            player.errorMessage = nil
            player.resume()
            for _ in 0..<40 where player.currentTime < 21.5 { try await Task.sleep(for: .milliseconds(250)) }
        }
        #expect((21.5...30).contains(player.currentTime), "advanced from 0:20: \(player.currentTime)")

        player.pause()
        try await Task.sleep(for: .seconds(1))
        let saved = try #require(try await client.mediaProgress()[ProgressKey(itemID: opus.id)])
        #expect(abs(saved.currentTime - player.currentTime) < 1)
        await player.stop()
    }

    /// A podcast's own speed and intro skip apply to its episodes; books use the default speed.
    @MainActor
    @Test func appliesShowSpeedAndSkipsIntro() async throws {
        let client = try await liveClient()
        let podcasts = try #require(try await client.libraries().first { $0.mediaType == .podcast })
        let show = try #require(try await client.items(in: podcasts.id, page: 0, limit: 50).results.first { $0.title == "Signal and Noise" })
        let episode = try #require(try await client.item(show.id).media.episodes?.first)
        try await client.setProgress(itemID: show.id, episodeID: episode.id, currentTime: 0, duration: 40)

        let shows = ShowSettingsStore(fileURL: nil)
        shows.update(show.id) { $0.speed = 1.5; $0.skipIntro = 15 }
        let player = Player.forTests(client, shows: shows)
        await player.play(show, episode: episode)
        #expect(player.rate == 1.5)
        #expect((15...18).contains(player.currentTime), "started after the intro: \(player.currentTime)")

        // Part-way through, the intro is behind us: no skip.
        await player.seek(to: 5)
        await player.stop()
        try await Task.sleep(for: .milliseconds(300))
        await player.play(show, episode: episode)
        #expect((4...8).contains(player.currentTime), "resumed where it was: \(player.currentTime)")

        // Played again after its end, it starts over: after the intro.
        await player.seek(to: player.duration - 1)
        for _ in 0..<40 where player.isPlaying { try await Task.sleep(for: .milliseconds(100)) }
        player.resume()
        for _ in 0..<40 where player.isAwaitingAudio { try await Task.sleep(for: .milliseconds(100)) }
        #expect(player.isPlaying)
        #expect((15...18).contains(player.currentTime), "started over after the intro: \(player.currentTime)")
        #expect(player.queue.contains(show, episode: episode))

        await player.play(try await liveItem("Moby-Dick", client))
        #expect(player.rate == Preferences.defaultRate)
        await player.stop()
    }

    /// The sleep timer outlives the episode: when it ends, the next one in the Queue plays with
    /// the same timer running.
    @MainActor
    @Test func sleepTimerRunsOnIntoTheNextEpisode() async throws {
        let client = try await liveClient()
        let (show, first, second) = try await signalAndNoise(client)
        let player = Player.forTests(client)
        await player.play(show, episode: first)
        player.queue.add(show, episode: second, at: .next, playing: player.currentKey)
        let timer = Player.SleepTimer.until(Date().addingTimeInterval(300), minutes: 5)
        player.setSleepTimer(timer)

        await player.seek(to: player.duration - 1.5)
        let next = ProgressKey(itemID: show.id, episodeID: second.id)
        for _ in 0..<40 where !(player.currentKey == next && player.isPlaying) { try await Task.sleep(for: .milliseconds(250)) }
        #expect(player.currentKey == next)
        #expect(player.isPlaying)
        #expect(player.sleepTimer == timer)

        await player.stop()
        #expect(player.sleepTimer == .off)
    }

    /// "End of chapter" stops at the end of a chapter; in the last one that is the end of the
    /// episode, where the next one is loaded and waits. Play right after extends the timer.
    @MainActor
    @Test func endOfChapterTimerStopsAtTheEndOfTheEpisode() async throws {
        let client = try await liveClient()
        let (show, next, chaptered) = try await signalAndNoise(client)
        let player = Player.forTests(client)
        await player.play(show, episode: chaptered)
        player.queue.add(show, episode: next, at: .next, playing: player.currentKey)
        #expect(player.timeline?.chapters.map(\.end) == [15, 30, 40])

        await player.seek(to: 13.5)
        player.setSleepTimer(.endOfChapter)
        for _ in 0..<40 where player.isPlaying { try await Task.sleep(for: .milliseconds(250)) }
        #expect((14.5...15.5).contains(player.currentTime), "stopped at the chapter's end: \(player.currentTime)")
        #expect(player.sleepTimer == .off)

        await player.seek(to: 38.5) // the last chapter, Credits
        player.setSleepTimer(.endOfChapter)
        player.resume()
        let nextKey = ProgressKey(itemID: show.id, episodeID: next.id)
        for _ in 0..<40 where player.currentKey != nextKey || player.isLoading { try await Task.sleep(for: .milliseconds(250)) }
        #expect(player.currentKey == nextKey)
        #expect(!player.isPlaying, "the next episode waits")
        #expect(player.sleepTimer == .off)
        // Silent too, not only shown as paused.
        let waiting = player.avPlayer.currentTime().seconds
        try await Task.sleep(for: .seconds(1.5))
        #expect(player.avPlayer.rate == 0)
        #expect(abs(player.avPlayer.currentTime().seconds - waiting) < 0.1, "the audio played on: \(waiting) → \(player.avPlayer.currentTime().seconds)")

        player.resume()
        #expect(player.sleepTimer == .endOfChapter, "Play right after extends the timer")
        for _ in 0..<20 where !player.isPlaying { try await Task.sleep(for: .milliseconds(250)) }
        #expect(player.isPlaying)
        await player.stop()
    }

    /// Signal and Noise's two episodes, oldest first, both unplayed. The newer one has chapters.
    private func signalAndNoise(_ client: APIClient) async throws -> (LibraryItem, Episode, Episode) {
        let podcasts = try #require(try await client.libraries().first { $0.mediaType == .podcast })
        let show = try #require(try await client.items(in: podcasts.id, page: 0, limit: 50).results.first { $0.title == "Signal and Noise" })
        let episodes = try #require(try await client.item(show.id).media.episodes).sorted { ($0.publishedAt ?? 0) < ($1.publishedAt ?? 0) }
        try #require(episodes.count == 2)
        for episode in episodes { try await client.setProgress(itemID: show.id, episodeID: episode.id, currentTime: 0, duration: 40) }
        return (show, episodes[0], episodes[1])
    }

    /// Two taps in quick succession: only the last one plays, and nothing is left half-started.
    @MainActor
    @Test func theLastOfOverlappingPlayRequestsWins() async throws {
        let client = try await liveClient()
        let moby = try await liveItem("Moby-Dick", client)
        let study = try await liveItem("A Study in Scarlet", client)
        let player = Player.forTests(client)

        let first = Task { await player.play(moby) }
        while !player.isLoading { await Task.yield() } // the first request is under way
        #expect(player.loadingKey?.itemID == moby.id)
        let second = Task { await player.play(study) }
        while player.loadingKey?.itemID != study.id { await Task.yield() }
        await first.value
        // Still loading: the newer request, not the one that just ended, says when it is done.
        #expect(player.loadingKey?.itemID == study.id)
        await second.value

        #expect(player.loaded?.key.itemID == study.id)
        #expect(player.isPlaying)
        #expect(player.loadingKey == nil)
        #expect(player.queue.entries.map(\.title) == ["A Study in Scarlet", "Moby-Dick"])
        await player.stop()
    }

    @Test func bookmarksRoundTrip() async throws {
        let client = try await liveClient()
        let moby = try await liveItem("Moby-Dick", client)
        for old in try await client.bookmarks(itemID: moby.id) { try await client.removeBookmark(old) }

        let later = try await client.addBookmark(itemID: moby.id, time: 85, title: "3. The Spouter-Inn · 1:25")
        _ = try await client.addBookmark(itemID: moby.id, time: 12, title: "1. Loomings · 0:12")
        #expect(later.time == 85)
        #expect(try await client.bookmarks(itemID: moby.id).map(\.time) == [12, 85])

        try await client.removeBookmark(later)
        #expect(try await client.bookmarks(itemID: moby.id).map(\.title) == ["1. Loomings · 0:12"])
    }

    /// The server lists a chapter's title and times; its picture and link come out of the file,
    /// here while it is streamed.
    @MainActor
    @Test func readsChapterPicturesAndLinksFromTheFile() async throws {
        let client = try await liveClient()
        let podcasts = try #require(try await client.libraries().first { $0.mediaType == .podcast })
        let show = try #require(try await client.items(in: podcasts.id, page: 0, limit: 50).results.first { $0.title == "Field Notes Radio" })
        let episode = try #require(try await client.item(show.id).media.episodes?.first { $0.title.hasSuffix("The Night Ferry") })

        let player = Player.forTests(client)
        await player.play(show, episode: episode, paused: true)
        #expect(player.timeline?.chapters.map(\.title) == ["Cold open", "The story", "Credits"])
        for _ in 0..<40 where player.chapterArt.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
        #expect(player.chapterArt.map(\.start) == [0, 15, 30])
        #expect(player.chapterArt.map { $0.picture != nil } == [true, true, false])
        #expect(player.chapterArt(at: 5)?.link?.absoluteString.hasSuffix("/cold-open") == true)
        #expect(player.chapterArt(at: 20)?.link == nil)
        #expect(player.chapterArt(at: 35)?.link?.absoluteString.hasSuffix("/credits") == true)

        await player.stop()
        #expect(player.chapterArt.isEmpty)
    }

    private func liveClient() async throws -> APIClient {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        return APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
    }

    private func liveItem(_ title: String, _ client: APIClient) async throws -> LibraryItem {
        let books = try #require(try await client.libraries().first { $0.mediaType == .book })
        return try #require(try await client.items(in: books.id, page: 0, limit: 50).results.first { $0.title == title })
    }
}

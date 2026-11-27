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
        #expect(client.trackURL(session: session, track: session.audioTracks[1]).absoluteString == "https://abs.test/public/session/\(session.id)/track/2")
    }

    @Test func syncSendsPositionAndListenedTime() async throws {
        let server = StubServer { _ in (200, Data("OK".utf8)) }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)

        try await client.syncSession("s1", currentTime: 70.5, timeListened: 15, duration: 135)
        try await client.updateProgress(itemID: "item1", episodeID: nil, currentTime: 67.5, duration: 135)

        #expect(server.requests[0].url?.path() == "/api/session/s1/sync")
        #expect(server.requests[0].jsonBody?["currentTime"] as? Double == 70.5)
        #expect(server.requests[0].jsonBody?["timeListened"] as? Double == 15)
        #expect(server.requests[1].httpMethod == "PATCH")
        #expect(server.requests[1].url?.path() == "/api/me/progress/item1")
        #expect(server.requests[1].jsonBody?["progress"] as? Double == 0.5)
        #expect(server.requests[1].jsonBody?["isFinished"] as? Bool == false)
    }
}

extension LiveServerTests {
    /// Real audio from the dev server, muted: resume point, crossing into the next file,
    /// speed, seeking back across files, chapter skip, and progress saved on the server.
    @MainActor
    @Test func playsBookAcrossFiles() async throws {
        let client = try await liveClient()
        let pride = try await liveItem("Pride and Prejudice", client)
        try await client.updateProgress(itemID: pride.id, episodeID: nil, currentTime: 43, duration: 135)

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

    private func liveClient() async throws -> APIClient {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        return APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
    }

    private func liveItem(_ title: String, _ client: APIClient) async throws -> LibraryItem {
        let books = try #require(try await client.libraries().first { $0.mediaType == .book })
        return try #require(try await client.items(in: books.id, page: 0, limit: 50).results.first { $0.title == title })
    }
}

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CabsKit

@Suite struct EpisodeArtworkTests {
    @Test func readsThePictureInAnEpisodeFileAndScalesItDown() async throws {
        let file = try TestMP3.file(frames: [TestMP3.picture(TestMP3.png(side: 1200))])
        defer { try? FileManager.default.removeItem(at: file) }
        let data = try #require(await DownloadManager.embeddedArtwork(in: file, maxPixels: 300))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 300)
        #expect(image.height == 300)
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
    }

    /// An episode whose file is `file` on a server that answers byte ranges of it (as file 77).
    private func onServer(_ file: URL, ino: String = "77") throws -> (Episode, StubServer, APIClient) {
        let bytes = try Data(contentsOf: file)
        let id = UUID().uuidString // its own place in the Caches folder
        let episode = try JSONDecoder().decode(Episode.self, from: JSONSerialization.data(withJSONObject: [
            "id": id, "libraryItemId": "pod1", "title": "Ep",
            "audioFile": ["ino": ino, "metadata": ["ext": ".mp3", "size": bytes.count]],
        ]))
        let server = StubServer { request in
            guard request.url?.path() == "/api/items/pod1/file/77/download",
                  let range = request.value(forHTTPHeaderField: "Range")?.trimmingPrefix("bytes=").split(separator: "-").compactMap({ Int($0) }),
                  range.count == 2
            else { return (404, Data()) }
            return (206, bytes.subdata(in: min(range[0], bytes.count)..<min(range[1] + 1, bytes.count)))
        }
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        return (episode, server, client)
    }

    @Test func readsThePictureFromTheStartOfTheFileOnTheServer() async throws {
        // Far more audio than is needed.
        let file = try TestMP3.file(seconds: 60, frames: [TestMP3.picture(TestMP3.png(side: 400))])
        defer { try? FileManager.default.removeItem(at: file) }
        let (episode, server, client) = try onServer(file)
        let whole = try Data(contentsOf: file)
        let tag = try #require(ServerEpisodeArtwork.id3Length(whole))
        #expect(tag + ServerEpisodeArtwork.audioBehindTag < whole.count / 2)

        let data = try #require(await ServerEpisodeArtwork.picture(of: episode, client: client, maxPixels: 300))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 300)
        // The tag's length, then the tag and a little audio: nothing more of the file.
        #expect(server.requests.compactMap { $0.value(forHTTPHeaderField: "Range") }
            == ["bytes=0-9", "bytes=0-\(tag + ServerEpisodeArtwork.audioBehindTag - 1)"])
        #expect(server.requests.map(\.allowsExpensiveNetworkAccess) == [true, true], "a small one: on any network")

        // Kept: the server isn't asked again.
        #expect(await ServerEpisodeArtwork.picture(of: episode, client: client) == data)
        #expect(ServerEpisodeArtwork.remembered(for: ProgressKey(itemID: "pod1", episodeID: episode.id)) == .some(data))
        #expect(server.requests.count == 2)
    }

    @Test func aLargePictureIsFetchedOnWiFiOnly() async throws {
        let large = TestMP3.frame("PRIV", Data(count: ServerEpisodeArtwork.largestOnMobileData))
        let file = try TestMP3.file(frames: [large, TestMP3.picture(TestMP3.png(side: 400))])
        defer { try? FileManager.default.removeItem(at: file) }
        let (episode, server, client) = try onServer(file)
        #expect(await ServerEpisodeArtwork.picture(of: episode, client: client) != nil)
        // Asking how long the tag is costs ten bytes anywhere; the tag itself waits for Wi-Fi.
        #expect(server.requests.map(\.allowsExpensiveNetworkAccess) == [true, false])
        #expect(server.requests.map(\.allowsConstrainedNetworkAccess) == [true, false])
    }

    @Test func aFileOnTheServerWithoutAPictureIsAskedOnce() async throws {
        let file = try TestMP3.file(frames: [])
        defer { try? FileManager.default.removeItem(at: file) }
        let (episode, server, client) = try onServer(file)
        let key = ProgressKey(itemID: "pod1", episodeID: episode.id)
        #expect(ServerEpisodeArtwork.remembered(for: key) == nil, "never looked")
        #expect(await ServerEpisodeArtwork.picture(of: episode, client: client) == nil)
        #expect(ServerEpisodeArtwork.remembered(for: key) == .some(nil), "looked: none")
        #expect(await ServerEpisodeArtwork.picture(of: episode, client: client) == nil)
        #expect(server.requests.count == 1)
    }

    @Test func aServerThatCannotBeReachedIsAskedAgain() async throws {
        let file = try TestMP3.file(frames: [])
        defer { try? FileManager.default.removeItem(at: file) }
        // The server answers 404 for this file.
        let (episode, server, client) = try onServer(file, ino: "gone")
        #expect(await ServerEpisodeArtwork.picture(of: episode, client: client) == nil)
        #expect(await ServerEpisodeArtwork.picture(of: episode, client: client) == nil)
        #expect(server.requests.count == 2, "nothing was remembered")
    }

    @Test func readsAnID3TagsLength() {
        #expect(ServerEpisodeArtwork.id3Length(Data("ID3".utf8) + Data([3, 0, 0, 0, 0, 0x02, 0x01])) == 10 + 257)
        #expect(ServerEpisodeArtwork.id3Length(Data("ID3".utf8) + Data([4, 0, 0x10, 0, 0, 0, 5])) == 25, "with a footer")
        #expect(ServerEpisodeArtwork.id3Length(Data([0xFF, 0xFB, 0x90, 0, 0, 0, 0, 0, 0, 0])) == nil)
        #expect(ServerEpisodeArtwork.id3Length(Data("ID3".utf8)) == nil)
    }

    @Test func aFileWithoutAPictureHasNone() async throws {
        let file = try TestMP3.file(frames: [])
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(await DownloadManager.embeddedArtwork(in: file) == nil)
    }
}

extension LiveServerTests {
    /// The server hands out the start of an episode's file, and the picture is in it. (The
    /// seeded show's first episode carries one, its second doesn't.)
    @Test func readsAnEpisodesPictureFromTheServersFile() async throws {
        let credentials = try await auth.login(server: config.url, username: config.username, password: config.password)
        let client = APIClient(credentials: credentials, store: InMemoryCredentialStore(credentials))
        let podcasts = try #require(try await client.libraries().first { $0.mediaType == .podcast })
        let show = try #require(try await client.allItems(in: podcasts.id).first { $0.title == "Signal and Noise" })
        let episodes = try #require(try await client.item(show.id).media.episodes)

        func picture(of title: String) async throws -> Data? {
            let episode = try #require(episodes.first { $0.title.contains(title) })
            let file = try #require(episode.file)
            let start = try #require(try await ServerEpisodeArtwork.start(ofFile: file.ino, in: show.id, client: client))
            let tag = try #require(ServerEpisodeArtwork.id3Length(start))
            #expect(start.count == min(tag + ServerEpisodeArtwork.audioBehindTag, Int(episode.fileSize ?? 0)), "the tag and a little audio, not the file")
            let copy = FileManager.default.temporaryDirectory.appending(path: "cabs-live-\(UUID().uuidString)\(file.ext)")
            defer { try? FileManager.default.removeItem(at: copy) }
            try start.write(to: copy)
            return await DownloadManager.embeddedArtwork(in: copy, maxPixels: 300)
        }
        #expect(try await picture(of: "Why Bridges Hum") != nil)
        #expect(try await picture(of: "Ep. 88") == nil)
    }
}

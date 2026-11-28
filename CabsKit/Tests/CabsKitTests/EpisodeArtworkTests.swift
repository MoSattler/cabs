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

    @Test func aFileWithoutAPictureHasNone() async throws {
        let file = try TestMP3.file(frames: [])
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(await DownloadManager.embeddedArtwork(in: file) == nil)
    }
}

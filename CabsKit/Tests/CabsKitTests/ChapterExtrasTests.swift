import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import CabsKit

@Suite struct ChapterExtrasTests {
    @Test func readsEachChaptersPictureAndLink() async throws {
        let png = try TestMP3.png(side: 800)
        let file = try TestMP3.file(seconds: 6, frames: [
            TestMP3.title("Chaptered"),
            TestMP3.tableOfContents(["a", "b", "c"]),
            TestMP3.chapter("a", 0, 2, [TestMP3.title("Opening"), TestMP3.picture(png), TestMP3.link("https://example.com/opening")]),
            TestMP3.chapter("b", 2, 4, [TestMP3.title("Middle"), TestMP3.picture(png)]),
            TestMP3.chapter("c", 4, 6, [TestMP3.title("Closing"), TestMP3.link("https://example.com/closing")]),
        ])
        defer { try? FileManager.default.removeItem(at: file) }

        let extras = await ChapterExtra.read(from: file, maxPixels: 200)
        #expect(extras.map(\.start) == [0, 2, 4])
        #expect(extras.map(\.link) == [URL(string: "https://example.com/opening"), nil, URL(string: "https://example.com/closing")])
        #expect(extras.map { $0.picture != nil } == [true, true, false])
        let picture = try #require(extras.first?.picture)
        let source = try #require(CGImageSourceCreateWithData(picture as CFData, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 200)
    }

    @Test func aFileWithoutChaptersHasNone() async throws {
        let file = try TestMP3.file(frames: [TestMP3.title("Plain")])
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(await ChapterExtra.read(from: file).isEmpty)
    }

    /// The link is text out of a file: only web addresses become links.
    @Test func onlyWebAddressesAreLinks() {
        #expect(ChapterExtra.webLink(" https://example.com/a?b=1 ") == URL(string: "https://example.com/a?b=1"))
        #expect(ChapterExtra.webLink("http://example.com") == URL(string: "http://example.com"))
        #expect(ChapterExtra.webLink("tel:112") == nil)
        #expect(ChapterExtra.webLink("file:///etc/passwd") == nil)
        #expect(ChapterExtra.webLink("javascript:alert(1)") == nil)
        #expect(ChapterExtra.webLink("example.com") == nil)
        #expect(ChapterExtra.webLink("") == nil)
    }
}

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CabsKit

@Suite struct EpisodeArtworkTests {
    @Test func readsThePictureInAnEpisodeFileAndScalesItDown() async throws {
        let file = try Self.mp3(withPicture: Self.png(side: 1200))
        defer { try? FileManager.default.removeItem(at: file) }
        let data = try #require(await DownloadManager.embeddedArtwork(in: file, maxPixels: 300))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 300)
        #expect(image.height == 300)
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
    }

    @Test func aFileWithoutAPictureHasNone() async throws {
        let file = try Self.mp3(withPicture: nil)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(await DownloadManager.embeddedArtwork(in: file) == nil)
    }

    /// A second of silent MP3, with the picture in an ID3 tag as podcast files carry it.
    private static func mp3(withPicture picture: Data?) throws -> URL {
        var file = Data()
        if let picture {
            var frame = Data([0]) + Data("image/png".utf8) + Data([0, 3, 0]) + picture // encoding, type, front cover, no description
            frame = Data("APIC".utf8) + bigEndian(frame.count) + Data([0, 0]) + frame
            let size = frame.count // the tag's size is written 7 bits to a byte
            file += Data("ID3".utf8) + Data([3, 0, 0]) + Data([UInt8(size >> 21 & 0x7F), UInt8(size >> 14 & 0x7F), UInt8(size >> 7 & 0x7F), UInt8(size & 0x7F)]) + frame
        }
        // MPEG-1 Layer III, 128 kbit/s, 44.1 kHz: a header and 413 zero bytes is a silent frame.
        for _ in 0..<40 { file += Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 413) }
        let url = FileManager.default.temporaryDirectory.appending(path: "cabs-artwork-\(UUID().uuidString).mp3")
        try file.write(to: url)
        return url
    }

    private static func bigEndian(_ value: Int) -> Data {
        Data([UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }

    private static func png(side: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.1, green: 0.5, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// Small MP3 files made in the tests, tagged the way podcast files are.
enum TestMP3 {
    /// `seconds` of silence after an ID3 tag holding `frames`.
    static func data(seconds: Int, frames: [Data]) -> Data {
        var file = Data()
        if !frames.isEmpty {
            let body = frames.reduce(Data(), +)
            let size = body.count // written 7 bits to a byte
            file += Data("ID3".utf8) + Data([3, 0, 0, UInt8(size >> 21 & 0x7F), UInt8(size >> 14 & 0x7F), UInt8(size >> 7 & 0x7F), UInt8(size & 0x7F)]) + body
        }
        // MPEG-1 Layer III, 128 kbit/s, 44.1 kHz: a header and 413 zero bytes is a silent frame of 26 ms.
        for _ in 0..<(seconds * 39) { file += Data([0xFF, 0xFB, 0x90, 0x00]) + Data(count: 413) }
        return file
    }

    /// The same in a temporary file, which the test removes.
    static func file(seconds: Int = 1, frames: [Data]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "cabs-test-\(UUID().uuidString).mp3")
        try data(seconds: seconds, frames: frames).write(to: url)
        return url
    }

    static func frame(_ id: String, _ body: Data) -> Data {
        Data(id.utf8) + bigEndian(body.count) + Data([0, 0]) + body
    }

    static func title(_ text: String) -> Data { frame("TIT2", Data([0]) + Data(text.utf8)) }

    /// A front-cover picture.
    static func picture(_ png: Data) -> Data { frame("APIC", Data([0]) + Data("image/png".utf8) + Data([0, 3, 0]) + png) }

    static func link(_ url: String) -> Data { frame("WXXX", Data([0, 0]) + Data(url.utf8)) }

    /// A chapter from `start` to `end` seconds holding `frames` (its title, picture, link).
    static func chapter(_ id: String, _ start: Int, _ end: Int, _ frames: [Data]) -> Data {
        frame("CHAP", Data(id.utf8) + Data([0]) + bigEndian(start * 1000) + bigEndian(end * 1000) + Data(repeating: 0xFF, count: 8) + frames.reduce(Data(), +))
    }

    static func tableOfContents(_ ids: [String]) -> Data {
        frame("CTOC", Data("toc".utf8) + Data([0, 3, UInt8(ids.count)]) + ids.reduce(Data()) { $0 + Data($1.utf8) + Data([0]) })
    }

    static func png(side: Int, red: CGFloat = 0.1) throws -> Data {
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: red, green: 0.5, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func bigEndian(_ value: Int) -> Data {
        Data([UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }
}

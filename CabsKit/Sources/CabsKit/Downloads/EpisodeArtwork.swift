import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// An episode's own picture. Audiobookshelf keeps one cover per podcast and none per episode,
/// but an episode's file can carry one: once the file is on the device it is read from there.
extension DownloadManager {
    /// The picture in the downloaded episode's file, scaled down; nil without a download or a
    /// picture. Read once and kept beside the file (an empty file notes that there is none).
    func episodeArtwork(for key: ProgressKey) async -> Data? {
        guard key.episodeID != nil, let file = localPlayback(for: key)?.urls.first else { return nil }
        let kept = file.deletingLastPathComponent().appending(path: "artwork.jpg")
        if let data = try? Data(contentsOf: kept) { return data.isEmpty ? nil : data }
        let data = await Self.embeddedArtwork(in: file)
        try? (data ?? Data()).write(to: kept, options: .atomic)
        return data
    }

    /// The artwork in an audio file's metadata as a JPEG at most `maxPixels` on its longer side.
    nonisolated static func embeddedArtwork(in file: URL, maxPixels: Int = 900) async -> Data? {
        guard let metadata = try? await AVURLAsset(url: file).load(.commonMetadata),
              let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork).first,
              let original = try? await item.load(.dataValue),
              let source = CGImageSourceCreateWithData(original as CFData, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? jpeg as Data : nil
    }
}

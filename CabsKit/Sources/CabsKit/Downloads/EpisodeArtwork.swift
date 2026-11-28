import AVFoundation

/// An episode's own picture. Audiobookshelf keeps one cover per podcast and none per episode,
/// but an episode's file can carry one: once the file is on the device it is read from there,
/// and before that from the start of the file on the server (`ServerEpisodeArtwork`).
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
              let original = try? await item.load(.dataValue)
        else { return nil }
        return ScaledPicture.jpeg(from: original, maxPixels: maxPixels)
    }
}

/// The picture in an episode's file that is still only on the server. An MP3 keeps it in the
/// ID3 tag at the very start, so the start of the file is all that is fetched: the tag and
/// a little audio behind it, which AVFoundation then reads like any file. Other formats keep
/// it elsewhere and get the podcast's cover. What was found (or that there is none) is kept
/// in the Caches folder, so each episode is asked for once.
enum ServerEpisodeArtwork {
    /// A larger tag isn't fetched. (Some podcasts put pictures of several megabytes in every
    /// episode: Hardcore History's are 5.4 MB.)
    static let largestTag = 16 * 1024 * 1024
    /// A tag above this is fetched on Wi-Fi only.
    static let largestOnMobileData = 1024 * 1024
    /// Audio kept behind the tag, so the file still reads as an MP3.
    static let audioBehindTag = 16 * 1024

    private static let folder = URL.cachesDirectory.appending(path: "Cabs/EpisodePictures", directoryHint: .isDirectory)

    private static func kept(_ episode: ProgressKey) -> URL {
        folder.appending(path: "\(episode.itemID)_\(episode.episodeID ?? "").jpg")
    }

    /// What an earlier look found: a picture, `.some(nil)` for none, or nil if never looked.
    static func remembered(for episode: ProgressKey) -> Data?? {
        guard let data = try? Data(contentsOf: kept(episode)) else { return nil }
        return .some(data.isEmpty ? nil : data)
    }

    /// The episode's picture, scaled down; nil when its file has none, or can't be asked now.
    static func picture(of episode: Episode, client: APIClient, maxPixels: Int = 900) async -> Data? {
        let key = ProgressKey(itemID: episode.libraryItemId, episodeID: episode.id)
        if let known = remembered(for: key) { return known }
        guard let file = episode.file else { return nil }
        let start: Data?
        do {
            start = try await self.start(ofFile: file.ino, in: episode.libraryItemId, client: client)
        } catch {
            return nil // not reached: look again another time
        }
        var picture: Data?
        if let start {
            let copy = FileManager.default.temporaryDirectory.appending(path: "cabs-start-\(UUID().uuidString)\(file.ext)")
            defer { try? FileManager.default.removeItem(at: copy) }
            if (try? start.write(to: copy)) != nil {
                picture = await DownloadManager.embeddedArtwork(in: copy, maxPixels: maxPixels)
            }
        }
        guard !Task.isCancelled else { return picture }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? (picture ?? Data()).write(to: kept(key), options: .atomic)
        return picture
    }

    /// The file's ID3 tag with a little audio behind it; nil when it doesn't start with one
    /// (or with one too large to be worth it). Its first ten bytes say how long the tag is.
    static func start(ofFile ino: String, in itemID: String, client: APIClient) async throws -> Data? {
        let header = try await client.fileBytes(0..<10, ofFile: ino, in: itemID)
        guard let tag = id3Length(header), tag <= largestTag else { return nil }
        // (More than was asked for: a server that ignores ranges sent the whole file.)
        if header.count > 10 { return header }
        return try await client.fileBytes(0..<(tag + audioBehindTag), ofFile: ino, in: itemID, onWiFiOnly: tag > largestOnMobileData)
    }

    /// The length of the ID3v2 tag `data` starts with, header included: "ID3", version, flags,
    /// then the size as four bytes of seven bits each (ID3v2 §3.1). Nil if there is no tag.
    static func id3Length(_ data: Data) -> Int? {
        let bytes = [UInt8](data.prefix(10))
        guard bytes.count == 10, bytes[0...2].elementsEqual("ID3".utf8), bytes[6...9].allSatisfy({ $0 < 0x80 }) else { return nil }
        let size = bytes[6...9].reduce(0) { $0 << 7 | Int($1) }
        let hasFooter = bytes[5] & 0x10 != 0
        return 10 + size + (hasFooter ? 10 : 0)
    }
}

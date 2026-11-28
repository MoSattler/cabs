import AVFoundation

/// What a chapter carries besides its title. Audiobookshelf passes on titles and times only;
/// a chapter's picture and link are in the audio file, and are read from there.
struct ChapterExtra: Sendable, Equatable {
    /// Where the chapter starts in its file, in seconds.
    let start: Double
    /// A JPEG, scaled down.
    let picture: Data?
    let link: URL?

    /// The chapters of the audio file at `url` (on the device or on the server), in order.
    /// Empty when the file has no chapters of its own or can't be read that way (a stream the
    /// server converts).
    static func read(from url: URL, maxPixels: Int = 900) async -> [ChapterExtra] {
        let asset = AVURLAsset(url: url)
        guard let locale = try? await asset.load(.availableChapterLocales).first,
              let groups = try? await asset.loadChapterMetadataGroups(withTitleLocale: locale, containingItemsWithCommonKeys: [.commonKeyArtwork])
        else { return [] }
        var extras: [ChapterExtra] = []
        for group in groups {
            var picture: Data?
            if let item = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierArtwork).first,
               let data = try? await item.load(.dataValue) {
                picture = ScaledPicture.jpeg(from: data, maxPixels: maxPixels)
            }
            var link: URL?
            if let item = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .id3MetadataUserURL).first,
               let text = try? await item.load(.stringValue) {
                link = webLink(text)
            }
            extras.append(ChapterExtra(start: group.timeRange.start.seconds, picture: picture, link: link))
        }
        return extras.sorted { $0.start < $1.start }
    }

    /// Links come out of a file anyone may have made: only web addresses are offered.
    static func webLink(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host() != nil
        else { return nil }
        return url
    }
}

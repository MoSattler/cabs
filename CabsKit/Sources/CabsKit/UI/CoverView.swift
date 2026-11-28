import SwiftUI

#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
extension Image {
    init(platformImage: PlatformImage) { self.init(uiImage: platformImage) }
}
#elseif canImport(AppKit)
import AppKit
typealias PlatformImage = NSImage
extension Image {
    init(platformImage: PlatformImage) { self.init(nsImage: platformImage) }
}
#endif

/// Square cover art. While the image is on its way the square is plain, so nothing is drawn
/// that is replaced a moment later; when there is none it shows the title set in type, like
/// the design's placeholder covers. For an episode it shows the picture in the
/// episode's own file once that is on the device, and the podcast's cover otherwise.
struct CoverView: View {
    let item: LibraryItem
    let client: APIClient
    /// Pixel width to ask the server for.
    var pixelWidth = 400
    var cornerRadius: CGFloat = 10
    /// The episode shown, when it is one.
    var episodeID: String?

    @Environment(Player.self) private var player: Player?
    @State private var image: PlatformImage?
    /// Looked for, and there is none (or it can't be had right now).
    @State private var hasNone = false

    var body: some View {
        // A cover seen before in this run is there from the first frame.
        let image = image ?? (downloadedEpisode == nil ? CoverMemoryCache.shared.object(forKey: cacheKey as NSString) : nil)
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(platformImage: image).resizable().scaledToFill()
                } else if hasNone {
                    GeometryReader { geometry in placeholder(side: geometry.size.width) }
                }
            }
            .background(Theme.raised)
            .clipShape(.rect(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
            .task(id: loadKey) { await load() }
    }

    private var cacheKey: String { "\(item.id)-\(Int(item.updatedAt))-\(pixelWidth)" }

    /// The episode, once its file is on the device.
    private var downloadedEpisode: ProgressKey? {
        guard let episodeID, let player else { return nil }
        let key = ProgressKey(itemID: item.id, episodeID: episodeID)
        return player.downloads.state(of: key) == .done ? key : nil
    }

    /// Loads again when the item changes and when the episode's file arrives or goes.
    private var loadKey: String { "\(cacheKey)-\(downloadedEpisode?.episodeID ?? "")" }

    private func placeholder(side: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: side * 0.04) {
            Spacer(minLength: 0)
            Text(item.title)
                .font(.system(size: max(10, side * 0.13), weight: .semibold, design: .serif))
                .lineLimit(3)
                .minimumScaleFactor(0.5)
            if let author = item.author {
                Text(author.uppercased())
                    .font(.system(size: max(7, side * 0.07), weight: .semibold))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(Theme.secondary)
        .padding(side * 0.09)
        .frame(width: side, height: side, alignment: .bottomLeading)
    }

    private func load() async {
        // Runs again when the item changes: never keep showing the previous item's cover.
        hasNone = false
        if let episode = downloadedEpisode, let player {
            let ownKey = "\(episode.itemID)-\(episode.episodeID ?? "")-own" as NSString
            let wanted = loadKey
            image = CoverMemoryCache.shared.object(forKey: ownKey)
            if image != nil { return }
            if let data = await player.downloads.episodeArtwork(for: episode), let decoded = PlatformImage(data: data) {
                CoverMemoryCache.shared.setObject(decoded, forKey: ownKey)
                if wanted == loadKey { image = decoded }
                return
            }
            guard wanted == loadKey else { return }
        }
        let key = cacheKey
        image = CoverMemoryCache.shared.object(forKey: key as NSString)
        if image != nil { return }
        var data = await CoverFiles.data(for: key)
        if data == nil, let fetched = try? await client.cover(of: item, width: pixelWidth) {
            data = fetched
            await CoverFiles.save(fetched, for: key)
        }
        guard key == cacheKey else { return }
        guard let data, let decoded = PlatformImage(data: data) else {
            hasNone = true
            return
        }
        CoverMemoryCache.shared.setObject(decoded, forKey: key as NSString)
        image = decoded
    }
}

/// Cover files in the Caches folder, which the system may empty when space runs low. The
/// server sends no cache headers for covers, so the key (item, its `updatedAt`, size) decides
/// when a cover is fetched again.
private enum CoverFiles {
    private static let folder = URL.cachesDirectory.appending(path: "Cabs/Covers", directoryHint: .isDirectory)

    static func data(for key: String) async -> Data? {
        try? Data(contentsOf: folder.appending(path: key))
    }

    static func save(_ data: Data, for key: String) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appending(path: key), options: .atomic)
    }
}

/// Decoded covers, so scrolling back doesn't decode again.
@MainActor
private enum CoverMemoryCache {
    static let shared: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.countLimit = 200
        return cache
    }()
}

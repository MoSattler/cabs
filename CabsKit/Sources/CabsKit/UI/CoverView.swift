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
/// that is replaced a moment later, except that the last cover of an item that has changed since
/// stays until the new one is there; when there is none it shows the title set in type, like
/// the design's placeholder covers. For an episode it shows the picture in the episode's own
/// file: read on the device once the file is there, and from the server before that, with
/// the podcast's cover in its place until it is known, and for good when the file has none.
struct CoverView: View {
    let item: LibraryItem
    let client: APIClient
    /// Pixel width to ask the server for.
    var pixelWidth = 400
    var cornerRadius: CGFloat = 10
    /// The episode shown, when it is one.
    var episodeID: String?
    /// The episode itself, where it is at hand: its picture can then be read from the server.
    var episode: Episode?

    @Environment(Player.self) private var player: Player?
    @State private var image: PlatformImage?
    /// Looked for, and there is none (or it can't be had right now).
    @State private var hasNone = false

    var body: some View {
        // A cover seen before in this run is there from the first frame.
        let image = image ?? ownKey.flatMap { CoverMemoryCache.shared.object(forKey: $0) }
            ?? (downloadedEpisode == nil ? CoverMemoryCache.shared.object(forKey: cacheKey as NSString) : nil)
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

    /// Where the episode's own picture is remembered.
    private var ownKey: NSString? { episodeID.map { "\(item.id)-\($0)-own" as NSString } }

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
        let wanted = loadKey
        if let ownKey, let own = CoverMemoryCache.shared.object(forKey: ownKey) {
            image = own
            return
        }
        // On the device: the file is read at once, so its picture comes before the cover.
        if let episode = downloadedEpisode, let player,
           await showOwn(player.downloads.episodeArtwork(for: episode), for: wanted) { return }
        guard wanted == loadKey else { return }
        let cover = await cover()
        guard !Task.isCancelled, wanted == loadKey else { return }
        image = cover
        // On the server only: the cover stands in while the file is asked.
        if downloadedEpisode == nil, let episodeID {
            let key = ProgressKey(itemID: item.id, episodeID: episodeID)
            let own: Data? = if let episode { await ServerEpisodeArtwork.picture(of: episode, client: client) }
                else { ServerEpisodeArtwork.remembered(for: key) ?? nil }
            if await showOwn(own, for: wanted) { return }
        }
        if image == nil, wanted == loadKey { hasNone = true }
    }

    /// Shows the episode's own picture, if there is one and it is still the one wanted.
    private func showOwn(_ data: Data?, for wanted: String) async -> Bool {
        guard let data, let ownKey, let decoded = PlatformImage(data: data) else { return false }
        CoverMemoryCache.shared.setObject(decoded, forKey: ownKey)
        guard wanted == loadKey else { return false }
        image = decoded
        return true
    }

    /// The book's or podcast's cover: from memory, the Caches folder or the server. While the
    /// server is asked for a new one, and if it can't be, the last one is shown.
    private func cover() async -> PlatformImage? {
        let key = cacheKey as NSString
        if let cached = CoverMemoryCache.shared.object(forKey: key) { return cached }
        guard item.hasCover else { return nil }
        let kept = await CoverFiles.kept(for: item, width: pixelWidth)
        var cover = kept.flatMap { PlatformImage(data: $0.data) }
        if kept?.isCurrent != true {
            if let cover, !Task.isCancelled { image = cover }
            guard let fetched = try? await client.cover(of: item, width: pixelWidth) else { return cover }
            await CoverFiles.keep(fetched, for: item, width: pixelWidth)
            cover = PlatformImage(data: fetched)
        }
        if let cover { CoverMemoryCache.shared.setObject(cover, forKey: key) }
        return cover
    }
}

/// Cover files in the Caches folder, which the system may empty when space runs low: the last one
/// of each item and size. The server sends no cache headers for covers, so the item's `updatedAt`,
/// which is part of the file's name, decides when a cover is fetched again.
enum CoverFiles {
    static let folder = URL.cachesDirectory.appending(path: "Cabs/Covers", directoryHint: .isDirectory)

    /// The last cover kept. It is current unless the item has changed since.
    static func kept(for item: LibraryItem, width: Int) async -> (data: Data, isCurrent: Bool)? {
        let date = Int(item.updatedAt)
        if let data = try? Data(contentsOf: file(item.id, date, width)) { return (data, true) }
        guard let last = dates(item.id, width).max(), let data = try? Data(contentsOf: file(item.id, last, width)) else { return nil }
        return (data, last > date)
    }

    /// Keeps a cover in place of the item's former ones.
    static func keep(_ data: Data, for item: LibraryItem, width: Int) async {
        let date = Int(item.updatedAt)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? data.write(to: file(item.id, date, width), options: .atomic)) != nil else { return }
        for former in dates(item.id, width) where former < date {
            try? FileManager.default.removeItem(at: file(item.id, former, width))
        }
    }

    private static func file(_ id: String, _ date: Int, _ width: Int) -> URL {
        folder.appending(path: "\(id)-\(date)-\(width)")
    }

    /// The dates there are files for.
    private static func dates(_ id: String, _ width: Int) -> [Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        return names.compactMap { name in
            guard name.hasPrefix("\(id)-"), name.hasSuffix("-\(width)") else { return nil }
            return Int(name.dropFirst(id.count + 1).dropLast("-\(width)".count))
        }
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

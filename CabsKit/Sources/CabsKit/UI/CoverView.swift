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

/// Square cover art. Until the image arrives (or when there is none) it shows the title set
/// in type, like the design's placeholder covers.
struct CoverView: View {
    let item: LibraryItem
    let client: APIClient
    /// Pixel width to ask the server for.
    var pixelWidth = 400
    var cornerRadius: CGFloat = 10

    @State private var image: PlatformImage?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(platformImage: image).resizable().scaledToFill()
                } else {
                    GeometryReader { geometry in placeholder(side: geometry.size.width) }
                }
            }
            .background(Theme.raised)
            .clipShape(.rect(cornerRadius: cornerRadius))
            .accessibilityHidden(true)
            .task(id: cacheKey) { await load() }
    }

    private var cacheKey: String { "\(item.id)-\(Int(item.updatedAt))-\(pixelWidth)" }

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
        image = CoverMemoryCache.shared.object(forKey: cacheKey as NSString)
        if image != nil { return }
        guard let data = try? await client.cover(of: item, width: pixelWidth),
              let decoded = PlatformImage(data: data)
        else { return }
        CoverMemoryCache.shared.setObject(decoded, forKey: cacheKey as NSString)
        image = decoded
    }
}

/// Decoded covers, so scrolling back doesn't decode again. The URL cache keeps the bytes across launches.
@MainActor
private enum CoverMemoryCache {
    static let shared: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.countLimit = 200
        return cache
    }()
}

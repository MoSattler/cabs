import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A description from the server. Expanded books come with a plain-text version; podcasts and
/// episodes carry the HTML from their feed, which the system's HTML reader turns into text.
/// Shows nothing when there is no description.
struct DescriptionText: View {
    let plain: String?
    let html: String?

    @State private var converted: String?

    var body: some View {
        let text = plain?.nonEmpty ?? converted
        Group {
            if let text, !text.isEmpty {
                Text(text)
            }
        }
        // In a task, not in `body`: the HTML reader must run on the main thread, outside a view update.
        .task(id: html) {
            guard plain?.nonEmpty == nil else { return }
            converted = html.map(HTMLText.plain)
        }
    }
}

@MainActor
enum HTMLText {
    private static let cache = NSCache<NSString, NSString>()

    /// The text of an HTML fragment, read by `NSAttributedString`'s HTML importer.
    static func plain(_ html: String) -> String {
        if let cached = cache.object(forKey: html as NSString) { return cached as String }
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ]
        let text = (try? NSAttributedString(data: Data(html.utf8), options: options, documentAttributes: nil))?.string ?? html
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        cache.setObject(trimmed as NSString, forKey: html as NSString)
        return trimmed
    }
}

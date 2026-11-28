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
    /// Keeps the description's links, and web addresses written out in it, tappable.
    var links = false

    @State private var converted: String?
    @State private var linked: AttributedString?

    var body: some View {
        let text = plain?.nonEmpty ?? converted
        // A stack, not a Group: it exists while still empty, so the task below gets to run.
        VStack(spacing: 0) {
            if let linked, !linked.characters.isEmpty {
                Text(linked)
            } else if let text, !text.isEmpty {
                Text(text)
            }
        }
        // In a task, not in `body`: the HTML reader must run on the main thread, outside a view update.
        .task(id: html) {
            guard plain?.nonEmpty == nil else { return }
            if links {
                linked = html.map(HTMLText.linked)
            } else {
                converted = html.map(HTMLText.plain)
            }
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

    /// The text of an HTML fragment with its links kept, and with web addresses that are only
    /// written out (found by the system's data detector) made into links too.
    static func linked(_ html: String) -> AttributedString {
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ]
        let source = (try? NSAttributedString(data: Data(html.utf8), options: options, documentAttributes: nil)) ?? NSAttributedString(string: html)
        let text = NSMutableAttributedString(string: source.string)
        let whole = NSRange(location: 0, length: text.length)
        source.enumerateAttribute(.link, in: whole) { value, range, _ in
            if let value { text.addAttribute(.link, value: value, range: range) }
        }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for match in detector?.matches(in: text.string, range: whole) ?? [] {
            if let url = match.url, text.attribute(.link, at: match.range.location, effectiveRange: nil) == nil {
                text.addAttribute(.link, value: url, range: match.range)
            }
        }
        // Without the blank lines the importer leaves at either end.
        let string = text.string as NSString
        let kept = string.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted)
        let last = string.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: .backwards)
        guard kept.location != NSNotFound else { return AttributedString() }
        return AttributedString(text.attributedSubstring(from: NSRange(location: kept.location, length: NSMaxRange(last) - kept.location)))
    }
}

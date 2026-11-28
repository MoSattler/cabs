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
        let text = plain?.withoutShortcodes.nonEmpty ?? converted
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
        let key = html
        let html = html.withoutShortcodes
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ]
        let text = (try? NSAttributedString(data: Data(html.utf8), options: options, documentAttributes: nil))?.string ?? html
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        cache.setObject(trimmed as NSString, forKey: key as NSString)
        return trimmed
    }

    /// The text of an HTML fragment with its links kept, and with web addresses that are only
    /// written out (found by the system's data detector) made into links too.
    static func linked(_ html: String) -> AttributedString {
        let html = html.withoutShortcodes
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

extension String {
    /// Without the codes a website's page builder left in a description: WordPress
    /// "shortcodes" such as `[us_btn text="RSS Feed" link="…"]`, which mean something on the
    /// publisher's site only. A code is a bracketed name with `name=value` settings, or a
    /// pair like `[vc_row]…[/vc_row]`, whose content stays. Other brackets, "[Music]" say,
    /// are left alone.
    var withoutShortcodes: String {
        guard contains("[") else { return self }
        let value = #"(?:"[^"]*"|'[^']*'|“[^”]*”|&quot;.*?&quot;|&#8220;.*?&#8221;|[^\s\]"']+)"#
        let withSettings = try! Regex<(Substring, Substring)>(#"\[([a-z][a-z0-9_-]*)(?:\s+[a-z0-9_-]+\s*=\s*"# + value + #")+\s*/?\]"#).ignoresCase()
        let closing = try! Regex<(Substring, Substring)>(#"\[/([a-z][a-z0-9_-]*)\]"#).ignoresCase()
        // Every name that closes somewhere is a code, with settings or without.
        var text = self
        for name in Set(matches(of: closing).map { String($0.output.1) }) {
            let tag = try! Regex<Substring>(#"\[/?"# + NSRegularExpression.escapedPattern(for: name) + #"(?:\s[^\]]*)?\]"#).ignoresCase()
            text.replace(tag, with: "")
        }
        text.replace(withSettings, with: "")
        return text
    }
}

import Foundation
import Observation

/// The Library tab: every book and podcast the server shows this account, in one A–Z list.
@MainActor
@Observable
final class LibraryModel {
    /// One letter of the index and what is filed under it.
    struct Section: Identifiable, Equatable {
        /// "#", or "A" to "Z".
        let id: String
        var items: [LibraryItem]
    }

    /// Sorted the way the list shows them.
    private(set) var items: [LibraryItem] = []
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    private(set) var errorMessage: String?

    private let client: APIClient

    init(client: APIClient) {
        self.client = client
    }

    /// Takes off the list what was removed from the server here.
    func forget(_ ids: Set<String>) {
        items.removeAll { ids.contains($0.id) }
    }

    /// Loads all libraries at once and merges them. A refresh that fails keeps what's shown.
    func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let client = self.client
            let libraries = try await client.libraries()
            let loaded = try await withThrowingTaskGroup(of: [LibraryItem].self) { group in
                for library in libraries {
                    group.addTask { try await client.allItems(in: library.id) }
                }
                var all: [LibraryItem] = []
                for try await items in group { all += items }
                return all
            }
            items = loaded.sorted {
                switch $0.sortTitle.localizedStandardCompare($1.sortTitle) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: $0.id < $1.id
                }
            }
            hasLoaded = true
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// The list by letter, narrowed to titles and authors that contain `query`.
    /// What the list shows, in the order the choice offers them.
    enum Kind: String, CaseIterable, Sendable {
        case podcasts = "Podcasts", books = "Books"

        func has(_ item: LibraryItem) -> Bool {
            switch self {
            case .books: item.mediaType == .book
            case .podcasts: item.mediaType == .podcast
            }
        }
    }

    /// Whether there is anything to choose between: both books and podcasts.
    var hasBothKinds: Bool {
        items.contains { $0.mediaType == .book } && items.contains { $0.mediaType == .podcast }
    }

    /// `kind` nil is everything: for a server that has only books, or only podcasts.
    func sections(matching query: String, kind: Kind? = nil) -> [Section] {
        Self.sections(of: items, matching: query, kind: kind)
    }

    nonisolated static func sections(of items: [LibraryItem], matching query: String, kind: Kind? = nil) -> [Section] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var byLetter: [String: [LibraryItem]] = [:]
        for item in items where kind?.has(item) != false && (query.isEmpty || item.title.localizedStandardContains(query) || item.author?.localizedStandardContains(query) == true) {
            byLetter[indexLetter(for: item.sortTitle), default: []].append(item)
        }
        // "#" first, as in the index.
        return byLetter.keys.sorted().map { Section(id: $0, items: byLetter[$0] ?? []) }
    }

    /// The index letter a title is filed under: its first letter without accents, or "#".
    nonisolated static func indexLetter(for title: String) -> String {
        let first = title.trimmingCharacters(in: .whitespaces).prefix(1)
        let letter = first.folding(options: .diacriticInsensitive, locale: nil).uppercased()
        guard letter.count == 1, let character = letter.first, character.isASCII, character.isLetter else { return "#" }
        return letter
    }
}

enum Format {
    /// "7h 02m", "48m", "45s".
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600, minutes = total % 3600 / 60
        if hours > 0 { return "\(hours)h " + String(format: "%02dm", minutes) }
        if minutes > 0 { return "\(minutes)m" }
        return "\(total)s"
    }

    /// "12:41", "1:02:05".
    static func clock(_ seconds: Double) -> String {
        let total = max(Int(seconds.rounded(.down)), 0)
        let hours = total / 3600, minutes = total % 3600 / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    /// "1.0×", "1.5×".
    static func rate(_ rate: Float) -> String {
        String(format: "%.1f×", rate)
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    static func day(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// "Today", "Yesterday", "3 days ago"; from a week back, the date: "18 November".
    static func relativeDay(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        guard (0..<7).contains(days) else { return date.formatted(.dateTime.day().month(.wide).locale(locale)) }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.dateTimeStyle = .named
        formatter.formattingContext = .beginningOfSentence
        return formatter.localizedString(from: DateComponents(day: -days))
    }
}

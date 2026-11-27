import Foundation
import Observation

/// The Library tab: the server's libraries, and for the selected one its Continue Listening shelf
/// and a newest-first grid loaded page by page.
@MainActor
@Observable
final class LibraryModel {
    nonisolated static let pageSize = 60

    private(set) var libraries: [Library] = []
    private(set) var selectedID: String?
    private(set) var items: [LibraryItem] = []
    private(set) var total = 0
    private(set) var continueListening: [LibraryItem] = []
    private(set) var progress: [ProgressKey: MediaProgress] = [:]
    private(set) var isLoading = false
    private(set) var errorMessage: String?

    private let client: APIClient
    private var requestedID: String?
    private var nextPage = 0
    private var isLoadingMore = false

    init(client: APIClient) {
        self.client = client
    }

    var selectedLibrary: Library? { libraries.first { $0.id == selectedID } }

    /// Loads the libraries and opens the current one, else `preferredID`, else the first.
    func load(preferring preferredID: String?) async {
        isLoading = true
        defer { isLoading = false }
        await run {
            libraries = try await client.libraries()
            let wanted = selectedID ?? preferredID
            guard let id = libraries.first(where: { $0.id == wanted })?.id ?? libraries.first?.id else {
                selectedID = nil
                items = []
                total = 0
                continueListening = []
                return
            }
            try await open(id)
        }
    }

    func select(_ libraryID: String) async {
        guard libraryID != requestedID else { return }
        await run { try await open(libraryID) }
    }

    /// Call as each grid item appears; fetches the next page when the last loaded one shows.
    func loadMore(after item: LibraryItem) async {
        guard item.id == items.last?.id, items.count < total, !isLoadingMore, let id = selectedID else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        // A failed page is retried the next time the last item appears.
        guard let page = try? await client.items(in: id, page: nextPage, limit: Self.pageSize), selectedID == id else { return }
        let known = Set(items.map(\.id))
        items += page.results.filter { !known.contains($0.id) }
        total = page.total
        nextPage += 1
    }

    func progress(for item: LibraryItem) -> MediaProgress? {
        progress[ProgressKey(itemID: item.id, episodeID: item.recentEpisode?.id)]
    }

    /// Just the Continue Listening shelf and progress, after listening or coming back to the tab.
    func refreshProgress() async {
        guard let id = selectedID else { return }
        async let shelf = client.continueListening(in: id)
        async let progress = client.mediaProgress()
        guard let fresh = try? await (shelf, progress), selectedID == id else { return }
        continueListening = fresh.0
        self.progress = fresh.1
    }

    private func open(_ libraryID: String) async throws {
        requestedID = libraryID
        async let page = client.items(in: libraryID, page: 0, limit: Self.pageSize)
        async let shelf = client.continueListening(in: libraryID)
        async let progress = client.mediaProgress()
        let loaded: (ItemsPage, [LibraryItem], [ProgressKey: MediaProgress])
        do {
            loaded = try await (page, shelf, progress)
        } catch {
            // Let the same library be chosen again after a failed load.
            if requestedID == libraryID { requestedID = selectedID }
            throw error
        }
        // A newer selection won while this one loaded.
        guard requestedID == libraryID else { return }
        selectedID = libraryID
        items = loaded.0.results
        total = loaded.0.total
        nextPage = 1
        continueListening = loaded.1
        self.progress = loaded.2
    }

    private func run(_ work: () async throws -> Void) async {
        do {
            try await work()
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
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

    /// Descriptions from Audiobookshelf are often HTML from a feed or a metadata provider.
    static func plainText(_ html: String) -> String {
        var text = html
            .replacingOccurrences(of: "<br\\s*/?>|</p>", with: "\n", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (entity, character) in ["&nbsp;": " ", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&amp;": "&"] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

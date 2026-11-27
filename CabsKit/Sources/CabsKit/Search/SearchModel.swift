import Foundation
import Observation

/// Search across every library the user can see, grouped the way the results read best.
@MainActor
@Observable
final class SearchModel {
    struct Results: Equatable {
        var books: [LibraryItem] = []
        var podcasts: [LibraryItem] = []
        /// Podcast items whose `recentEpisode` is the matching episode.
        var episodes: [LibraryItem] = []
        var series: [String] = []
        var authors: [String] = []

        var isEmpty: Bool { books.isEmpty && podcasts.isEmpty && episodes.isEmpty && series.isEmpty && authors.isEmpty }
    }

    private(set) var results = Results()
    private(set) var searchedFor = ""
    private(set) var errorMessage: String?

    private let client: APIClient
    private var libraries: [Library]?

    init(client: APIClient) {
        self.client = client
    }

    /// Runs one search per library at once and merges them; results for an older query are dropped.
    func search(_ query: String) async {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            results = Results()
            searchedFor = ""
            errorMessage = nil
            return
        }
        do {
            let libraries = try await knownLibraries()
            let client = self.client
            let found = try await withThrowingTaskGroup(of: SearchPayload.self) { group in
                for library in libraries {
                    group.addTask { try await client.search(in: library.id, query: query) }
                }
                var payloads: [SearchPayload] = []
                for try await payload in group { payloads.append(payload) }
                return payloads
            }
            try Task.checkCancellation()
            results = Self.merge(found)
            searchedFor = query
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    nonisolated static func merge(_ payloads: [SearchPayload]) -> Results {
        var results = Results()
        var seen = Set<String>()
        for payload in payloads {
            for item in (payload.book ?? []).map(\.libraryItem) + (payload.series ?? []).flatMap(\.books) where seen.insert(item.id).inserted {
                results.books.append(item)
            }
            results.podcasts += (payload.podcast ?? []).map(\.libraryItem)
            results.episodes += (payload.episodes ?? []).map(\.libraryItem).filter { $0.recentEpisode != nil }
            results.series += (payload.series ?? []).map(\.series.name)
            results.authors += (payload.authors ?? []).map(\.name)
        }
        results.series = results.series.uniqued()
        results.authors = results.authors.uniqued()
        return results
    }

    private func knownLibraries() async throws -> [Library] {
        if let libraries { return libraries }
        let fetched = try await client.libraries()
        libraries = fetched
        return fetched
    }
}

extension Array where Element: Hashable {
    /// First occurrences, in order.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

/// `GET /api/libraries/:id/search`.
struct SearchPayload: Decodable, Sendable {
    struct Entry: Decodable, Sendable { let libraryItem: LibraryItem }
    struct SeriesEntry: Decodable, Sendable {
        struct Series: Decodable, Sendable { let name: String }
        let series: Series
        let books: [LibraryItem]
    }
    struct Author: Decodable, Sendable { let name: String }

    let book: [Entry]?
    let podcast: [Entry]?
    let episodes: [Entry]?
    let series: [SeriesEntry]?
    let authors: [Author]?
}

extension APIClient {
    func search(in libraryID: String, query: String) async throws -> SearchPayload {
        try await send("api/libraries/\(libraryID)/search", query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "20"),
        ]).decode(SearchPayload.self)
    }
}

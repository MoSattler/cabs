import SwiftUI

/// Search tab: books, authors, series, podcasts and episodes across every library.
struct SearchView: View {
    let client: APIClient

    @State private var model: SearchModel
    @State private var query = ""
    @Environment(Player.self) private var player

    init(client: APIClient) {
        self.client = client
        _model = State(initialValue: SearchModel(client: client))
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                section("Books", model.results.books) { item in
                    NavigationLink(value: item) { ResultRow(item: item, client: client, title: item.title, subtitle: [item.author, item.series].compactMap(\.self).joined(separator: " · ")) }
                        .contextMenu { QueueActions(item: item) }
                }
                if !model.results.authors.isEmpty {
                    Section("Authors") {
                        ForEach(model.results.authors, id: \.self) { author in
                            Button { query = author } label: { Label(author, systemImage: "person") }
                                .accessibilityHint("Searches for books by \(author)")
                                .listRowBackground(Theme.background)
                        }
                    }
                }
                if !model.results.series.isEmpty {
                    Section("Series") {
                        ForEach(model.results.series, id: \.self) { series in
                            Button { query = series } label: { Label(series, systemImage: "books.vertical") }
                                .listRowBackground(Theme.background)
                        }
                    }
                }
                section("Podcasts", model.results.podcasts) { item in
                    NavigationLink(value: item) { ResultRow(item: item, client: client, title: item.title, subtitle: item.author ?? "") }
                }
                section("Episodes", model.results.episodes) { item in
                    if let episode = item.recentEpisode {
                        Button { Task { await player.play(item, episode: episode) } } label: {
                            ResultRow(item: item, client: client, title: episode.title, subtitle: item.title)
                        }
                        .accessibilityHint("Plays the episode")
                        .contextMenu { QueueActions(item: item, episode: episode) }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .tint(Theme.text)
            .overlay { unavailable }
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Books, authors, podcasts, episodes")
            .fieldTraits(.search)
            .libraryDestinations(client: client)
            .task(id: query) {
                // Wait for a pause in typing before asking the server.
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await model.search(query)
            }
        }
    }

    /// What to show instead of results: a prompt, an error, or the system's "no results".
    @ViewBuilder
    private var unavailable: some View {
        if trimmed.count < 2 {
            ContentUnavailableView("Search your libraries", systemImage: "magnifyingglass", description: Text("Books, authors, series, podcasts and episodes."))
        } else if let error = model.errorMessage {
            ContentUnavailableView("Couldn't search", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if model.results.isEmpty && model.searchedFor == trimmed {
            ContentUnavailableView.search(text: trimmed)
        }
    }

    @ViewBuilder
    private func section<Row: View>(_ title: String, _ items: [LibraryItem], @ViewBuilder row: @escaping (LibraryItem) -> Row) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items, id: \.searchID) { item in
                    row(item).listRowBackground(Theme.background)
                }
            }
        }
    }

}

private struct ResultRow: View {
    let item: LibraryItem
    let client: APIClient
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            CoverView(item: item, client: client, pixelWidth: 200, cornerRadius: 6)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold)).lineLimit(2)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.footnote).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

extension LibraryItem {
    /// Episodes of one show share the item id; tell them apart in lists.
    var searchID: String { [id, recentEpisode?.id].compactMap(\.self).joined(separator: "/") }
}

import SwiftUI

/// Search tab: books, authors, series, podcasts and episodes across every library.
struct SearchView: View {
    let client: APIClient

    @State private var model: SearchModel
    @State private var query = ""
    @FocusState private var isFocused: Bool
    @Environment(Player.self) private var player

    init(client: APIClient) {
        self.client = client
        _model = State(initialValue: SearchModel(client: client))
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                ScreenTitle("Search")
                field
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                content
            }
            .screenBackground()
            .hidesNavigationBar()
            .libraryDestinations(client: client)
            .task(id: query) {
                // Wait for a pause in typing before asking the server.
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                await model.search(query)
            }
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.tertiary)
                .accessibilityHidden(true)
            TextField("Books, authors, podcasts, episodes", text: $query)
                .textFieldStyle(.plain)
                .fieldTraits(.search)
                .focused($isFocused)
                .submitLabel(.search)
                .accessibilityLabel("Search")
            if !query.isEmpty {
                Button {
                    query = ""
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.tertiary)
                }
                .buttonStyle(.plain)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Clear search")
            }
        }
        .font(.body)
        .foregroundStyle(Theme.text)
        .padding(.leading, 12)
        .frame(minHeight: 44)
        .background(Theme.surface, in: .rect(cornerRadius: 12))
    }

    @ViewBuilder
    private var content: some View {
        if trimmed.count < 2 {
            message("Search books, authors, series, podcasts and episodes in all your libraries.")
        } else if let error = model.errorMessage {
            message(error)
        } else if model.results.isEmpty && model.searchedFor == trimmed {
            message("No results for “\(trimmed)”.")
        } else {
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
            .scrollDismissesKeyboard(.immediately)
            .tint(Theme.text)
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

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Theme.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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

import SwiftUI

/// Search tab: finds podcasts in the directory and adds them to the server. (What is already
/// on the server is searched in the Library tab.)
struct SearchView: View {
    let client: APIClient

    @State private var model: PodcastSearchModel
    @State private var query = ""

    init(client: APIClient) {
        self.client = client
        _model = State(initialValue: PodcastSearchModel(client: client))
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                if !model.results.isEmpty {
                    Section {
                        ForEach(model.results) { podcast in
                            FoundPodcastRow(podcast: podcast, model: model)
                                .listRowBackground(Theme.background)
                        }
                    } footer: {
                        if model.canAdd == false {
                            Text("Only an admin of this server can add podcasts.")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .tint(Theme.text)
            .overlay { unavailable }
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Find podcasts to add")
            .fieldTraits(.search)
            .task { await model.load() }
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
            ContentUnavailableView("Find podcasts", systemImage: "magnifyingglass", description: Text("Search by name and add a podcast to your server. It follows the feed from then on."))
        } else if let error = model.errorMessage {
            ContentUnavailableView("Couldn't search", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if model.results.isEmpty && model.searchedFor == trimmed {
            ContentUnavailableView.search(text: trimmed)
        }
    }
}

private struct FoundPodcastRow: View {
    let podcast: FoundPodcast
    let model: PodcastSearchModel

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(podcast.title).font(.body.weight(.semibold)).lineLimit(2)
                if let artist = podcast.artistName?.nonEmpty {
                    Text(artist).font(.footnote).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                if !podcast.details.isEmpty {
                    Text(podcast.details).font(.footnote).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                if case .failed(let message) = model.adding[podcast.id] {
                    Text(message).font(.footnote).foregroundStyle(Theme.accent)
                }
            }
            Spacer(minLength: 0)
            status
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var status: some View {
        if model.isInLibrary(podcast) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 24))
                .foregroundStyle(Theme.positive)
                .frame(width: 44, height: 44)
                .accessibilityLabel("On your server")
        } else if model.adding[podcast.id] == .working {
            ProgressView()
                .frame(width: 44, height: 44)
                .accessibilityLabel("Adding \(podcast.title)")
        } else if model.canAdd == true {
            Button { Task { await model.add(podcast) } } label: {
                Image(systemName: "plus.circle")
                    .font(.system(size: 24))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add \(podcast.title) to your server")
        }
    }
}

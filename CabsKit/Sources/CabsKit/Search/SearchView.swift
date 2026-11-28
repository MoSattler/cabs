import SwiftUI

/// Search tab, after Castro's: finds podcasts in the directory by name; a result opens the
/// podcast's page, where it can be added to the server. (What is already on the server is
/// searched in the Library tab.)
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
        // The same stack as the other tabs: a podcast the server has opens as its own page,
        // and its episodes lead on from there.
        TabStack(client: client) {
            List(model.results) { podcast in
                NavigationLink(value: podcast) {
                    HStack(spacing: 12) {
                        PodcastArtwork(url: podcast.cover, side: 56, cornerRadius: 8)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(podcast.title).font(.body.weight(.semibold)).lineLimit(2)
                            if let artist = podcast.artistName?.nonEmpty {
                                Text(artist).font(.footnote).foregroundStyle(Theme.secondary).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        if model.isInLibrary(podcast) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Theme.positive)
                                .accessibilityLabel("On your server")
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowBackground(Theme.background)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .tint(Theme.text)
            .overlay { unavailable }
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Find podcasts")
            .fieldTraits(.search)
            .navigationDestination(for: FoundPodcast.self) { FoundPodcastPage(podcast: $0, model: model, client: client) }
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

/// A found podcast's artwork, straight from the directory (Apple's servers): the one thing
/// Cabs fetches that isn't on the user's own server.
struct PodcastArtwork: View {
    let url: String?
    let side: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:))) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Theme.raised
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: cornerRadius))
        .accessibilityHidden(true)
    }
}

/// A found podcast's page, after Castro's: artwork, title, author, website, description, the
/// Subscribe button, and the feed's episodes to look through.
private struct FoundPodcastPage: View {
    let podcast: FoundPodcast
    let model: PodcastSearchModel
    let client: APIClient

    @Environment(PodcastFeeds.self) private var podcastFeeds

    enum Order: String, CaseIterable { case newest = "Newest", oldest = "Oldest" }

    @State private var order = Order.newest
    @State private var query = ""
    @State private var showsWholeDescription = false

    private var feed: PodcastFeed? { model.feeds[podcast.id] }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The feed's episodes in the chosen order, or, while searching, those whose title has
    /// what was typed (nothing until something is), newest first.
    private func episodes(searching: Bool) -> [FeedEpisode] {
        let query = trimmedQuery
        let listed = (feed?.listed ?? []).filter { !searching || (!query.isEmpty && $0.title.localizedStandardContains(query)) }
        let newestFirst = searching || order == .newest
        return listed.sorted {
            let (a, b) = ($0.published ?? .distantPast, $1.published ?? .distantPast)
            return newestFirst ? a > b : a < b
        }
    }

    var body: some View {
        if let item = model.libraryItem(for: podcast) {
            // The server has it (or just got it): its own page, as in Castro, where a podcast
            // you subscribe to turns into the one in your library.
            PodcastDetailView(client: client, item: item)
                // The feed was read for this page already: the podcast's own page lists it.
                .onChange(of: item.id, initial: true) {
                    if let feed { podcastFeeds.adopt(feed, for: item.id) }
                }
        } else {
            found
        }
    }

    private var found: some View {
        SearchAware { isSearching in
            // As in Castro, a search has the screen to itself.
            let searching = isSearching || !trimmedQuery.isEmpty
            episodeList(episodes(searching: searching), searching: searching)
        }
        .inlineNavigationTitle("")
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search episodes")
        #else
        .searchable(text: $query, prompt: "Search episodes")
        #endif
        .task { await model.loadFeed(of: podcast) }
    }

    private func episodeList(_ episodes: [FeedEpisode], searching: Bool) -> some View {
        List {
            if !searching {
                header
                    .listRowBackground(Theme.background)
                    .listRowSeparator(.hidden)
            }
            if feed == nil, !searching {
                // A big feed takes a while to come through the server: say so, and say when
                // it failed, instead of showing a page with nothing on it.
                Group {
                    if model.loadingFeeds.contains(podcast.id) {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Loading description and episodes…").font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    } else if let message = model.feedErrors[podcast.id] {
                        LoadFailedView(message: message) { await model.loadFeed(of: podcast) }
                    }
                }
                .listRowBackground(Theme.background)
                .listRowSeparator(.hidden)
            }
            if feed != nil {
                if !searching {
                    Picker("Order", selection: $order) {
                        ForEach(Order.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Theme.background)
                    .listRowSeparator(.hidden)
                } else if episodes.isEmpty, !trimmedQuery.isEmpty {
                    ContentUnavailableView.search(text: trimmedQuery)
                        .listRowBackground(Theme.background)
                        .listRowSeparator(.hidden)
                }
                ForEach(episodes) { episode in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(episode.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        if !episode.details.isEmpty {
                            Text(episode.details).font(.footnote).foregroundStyle(Theme.secondary).lineLimit(1)
                        }
                        if let description = episode.descriptionPlain {
                            Text(description).font(.footnote).foregroundStyle(Theme.text.opacity(0.85)).lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Theme.background)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                PodcastArtwork(url: podcast.cover, side: 110, cornerRadius: 12)
                VStack(alignment: .leading, spacing: 4) {
                    Text(podcast.title)
                        .font(.title2.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    if let artist = podcast.artistName?.nonEmpty {
                        Text(artist).font(.subheadline.weight(.semibold))
                    }
                    if let site = (feed?.metadata.link ?? podcast.pageUrl).flatMap(ChapterExtra.webLink), let host = site.host() {
                        Link(destination: site) {
                            Text(host).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                        }
                    }
                }
            }
            if let description = (podcast.descriptionPlain?.nonEmpty ?? feed?.metadata.descriptionPlain?.nonEmpty) {
                Button { showsWholeDescription.toggle() } label: {
                    Text(description)
                        .font(.subheadline)
                        .lineLimit(showsWholeDescription ? nil : 3)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(Theme.text.opacity(0.85))
                }
                .buttonStyle(.plain)
                .accessibilityHint(showsWholeDescription ? "Shows less" : "Shows all of it")
            }
            subscribe
        }
        .padding(.vertical, 6)
    }

    /// Castro's Subscribe: here it adds the podcast to the server, which follows it from then on.
    @ViewBuilder
    private var subscribe: some View {
        if model.adding[podcast.id] == .working {
            ProgressView().accessibilityLabel("Subscribing")
        } else if model.canAdd == true {
            VStack(alignment: .leading, spacing: 8) {
                Button { Task { await model.add(podcast) } } label: {
                    Text("Subscribe")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.background)
                        .padding(.horizontal, 22)
                        .frame(minHeight: 40)
                        .background(Theme.text, in: .capsule)
                }
                .buttonStyle(.plain)
                if case .failed(let message) = model.adding[podcast.id] {
                    Text(message).font(.footnote).foregroundStyle(Theme.accent)
                }
            }
        } else if model.canAdd == false {
            Text("Only an admin of this server can add podcasts.")
                .font(.footnote)
                .foregroundStyle(Theme.secondary)
        }
    }
}

import SwiftUI

/// Library tab: every book and podcast in one A–Z list, with a search field and a letter index.
struct LibraryView: View {
    let app: AppModel
    let client: APIClient

    @State private var model: LibraryModel
    @State private var query = ""
    @State private var showsAccount = false
    @Environment(Player.self) private var player

    init(app: AppModel, client: APIClient) {
        self.app = app
        self.client = client
        _model = State(initialValue: LibraryModel(client: client))
    }

    var body: some View {
        NavigationStack {
            content
                .background(Theme.background)
                .refreshable { await model.load() }
                .task {
                    if !model.hasLoaded { await model.load() }
                }
                .libraryDestinations(client: client)
                .navigationTitle("Library")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.large)
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search library")
                #else
                .searchable(text: $query, prompt: "Search library")
                #endif
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Settings", systemImage: "gearshape") { showsAccount = true }
                    }
                }
        }
        .sheet(isPresented: $showsAccount) {
            SettingsSheet(app: app, client: client)
        }
    }

    /// One list from the start, so the navigation bar opens with its large title; loading,
    /// failure and emptiness lie over it.
    private var content: some View {
        let sections = model.sections(matching: query)
        return List {
            if let message = model.errorMessage, !model.items.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Theme.accent)
                    .listRowBackground(Theme.background)
            }
            ForEach(sections) { section in
                Section {
                    ForEach(section.items) { item in
                        NavigationLink(value: item) {
                            LibraryRow(item: item, client: client)
                        }
                        .listRowBackground(Theme.background)
                        .contextMenu {
                            if item.mediaType == .book { QueueActions(item: item) }
                        }
                    }
                }
                .indexLetter(section.id)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .letterIndexVisible()
        .overlay {
            if !model.items.isEmpty {
                if sections.isEmpty { ContentUnavailableView.search(text: query) }
            } else if let message = model.errorMessage {
                ScrollView {
                    VStack(spacing: 28) {
                        LoadFailedView(message: message) { await model.load() }
                        if !player.downloads.completed.isEmpty {
                            // The server can't be reached: what's on the device still plays.
                            DownloadsSection().padding(.horizontal, 20)
                        }
                    }
                }
            } else if model.hasLoaded {
                ContentUnavailableView("Nothing here yet", systemImage: "books.vertical", description: Text("This server has no books or podcasts you can see."))
            } else {
                ProgressView()
            }
        }
    }
}

/// One book or podcast: cover and title.
private struct LibraryRow: View {
    let item: LibraryItem
    let client: APIClient

    var body: some View {
        HStack(spacing: 14) {
            CoverView(item: item, client: client, pixelWidth: 200, cornerRadius: 6)
                .frame(width: 52, height: 52)
            Text(item.title)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel([item.title, item.author].compactMap(\.self).joined(separator: ", "))
    }
}

private extension View {
    /// Files a list section under a letter of the list's index. The system has had that index
    /// since iOS 26; before, the list simply has none.
    @ViewBuilder
    func indexLetter(_ letter: String) -> some View {
        if #available(iOS 26, macOS 26, *) {
            sectionIndexLabel(letter)
        } else {
            self
        }
    }

    @ViewBuilder
    func letterIndexVisible() -> some View {
        #if os(iOS)
        if #available(iOS 26, *) {
            listSectionIndexVisibility(.visible)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

extension View {
    /// Book and podcast screens for `NavigationLink(value: LibraryItem)`.
    func libraryDestinations(client: APIClient) -> some View {
        navigationDestination(for: LibraryItem.self) { LibraryItemScreen(item: $0, client: client) }
    }
}

/// The screen of a book or of a podcast.
struct LibraryItemScreen: View {
    let item: LibraryItem
    let client: APIClient

    var body: some View {
        switch item.mediaType {
        case .book: BookDetailView(client: client, item: item)
        case .podcast: PodcastDetailView(client: client, item: item)
        }
    }
}

struct ProgressBar: View {
    let fraction: Double
    var height: CGFloat = 3

    var body: some View {
        Capsule()
            .fill(Theme.hairline)
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    Capsule().fill(Theme.accent).frame(width: geometry.size.width * min(max(fraction, 0), 1))
                }
            }
            .accessibilityHidden(true)
    }
}

/// Something couldn't be loaded: what went wrong, and a way to try again.
struct LoadFailedView: View {
    let message: String
    let retry: () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't load", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") { Task { await retry() } }
        }
    }
}

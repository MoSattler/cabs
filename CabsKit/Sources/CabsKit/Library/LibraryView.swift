import SwiftUI

/// Library tab: an A–Z list with a search field and a letter index, of the podcasts or of
/// the books.
struct LibraryView: View {
    let app: AppModel
    let client: APIClient
    /// The tab's screens, kept by the tabs so the others can open a podcast here.
    let path: Binding<NavigationPath>

    @State private var model: LibraryModel
    @State private var query = ""
    @State private var showsAccount = false
    /// Podcasts until something else is chosen; kept between launches.
    @AppStorage("libraryKind") private var kind = LibraryModel.Kind.podcasts
    @Environment(Player.self) private var player
    @Environment(Unsubscriber.self) private var unsubscriber
    @Environment(\.scenePhase) private var scenePhase

    init(app: AppModel, client: APIClient, path: Binding<NavigationPath>) {
        self.app = app
        self.client = client
        self.path = path
        _model = State(initialValue: LibraryModel(client: client))
    }

    var body: some View {
        TabStack(client: client, path: path) {
            content
                .background(Theme.background)
                .refreshable { await model.load() }
                .task {
                    if !model.hasLoaded { await model.load() }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active, model.hasLoaded { Task { await model.load() } }
                }
                .onChange(of: unsubscriber.removed) { _, removed in model.forget(removed) }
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
        // With only books or only podcasts there is nothing to choose, and no stored choice
        // may hide them.
        let kind = model.hasBothKinds ? kind : nil
        let sections = model.sections(matching: query, kind: kind)
        return List {
            if model.hasBothKinds {
                Picker("Show", selection: $kind) {
                    ForEach(LibraryModel.Kind.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Theme.background)
                .listRowSeparator(.hidden)
            }
            if let message = model.errorMessage, !model.items.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Theme.accent)
                    .listRowBackground(Theme.background)
            }
            if !model.items.isEmpty, sections.isEmpty {
                // A row of the list, below the choice: laid over the list it would cover it.
                ContentUnavailableView.search(text: query)
                    .listRowBackground(Theme.background)
                    .listRowSeparator(.hidden)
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
                EmptyView()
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

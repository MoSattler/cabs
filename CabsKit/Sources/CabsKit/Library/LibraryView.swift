import SwiftUI

/// Library tab: library switcher, Continue Listening shelf and a cover grid, newest first.
struct LibraryView: View {
    let app: AppModel
    let client: APIClient

    @State private var model: LibraryModel
    @State private var showsAccount = false
    @Environment(Player.self) private var player
    @AppStorage("selectedLibraryID") private var storedLibraryID = ""

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    init(app: AppModel, client: APIClient) {
        self.app = app
        self.client = client
        _model = State(initialValue: LibraryModel(client: client))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ScreenTitle("Library") { serverButton }
                    content
                }
                .padding(.bottom, 24)
            }
            .background(Theme.background)
            .refreshable { await model.load(preferring: storedLibraryID) }
            .task {
                // Runs each time the tab comes back: pick up what was listened to meanwhile.
                if model.libraries.isEmpty {
                    await model.load(preferring: storedLibraryID)
                } else {
                    await model.refreshProgress()
                }
            }
            .onChange(of: player.isPlaying) { _, isPlaying in
                guard !isPlaying else { return }
                Task {
                    try? await Task.sleep(for: .seconds(1)) // let the pause reach the server
                    await model.refreshProgress()
                }
            }
            .onChange(of: model.selectedID) { _, id in
                if let id { storedLibraryID = id }
            }
            .libraryDestinations(client: client)
            .hidesNavigationBar()
        }
        .sheet(isPresented: $showsAccount) {
            SettingsSheet(app: app, client: client)
        }
    }

    private var serverButton: some View {
        Button {
            showsAccount = true
        } label: {
            HStack(spacing: 8) {
                Circle().fill(Theme.positive).frame(width: 8, height: 8)
                Text(client.serverURL.host() ?? "Server").lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(Theme.raised, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Settings")
    }

    @ViewBuilder
    private var content: some View {
        if model.libraries.isEmpty {
            Group {
                if model.isLoading {
                    ProgressView()
                } else if let message = model.errorMessage {
                    VStack(spacing: 28) {
                        RetryMessage(message: message) { await model.load(preferring: storedLibraryID) }
                        if !player.downloads.completed.isEmpty {
                            // The server can't be reached: what's on the device still plays.
                            DownloadsSection().padding(.horizontal, 20)
                        }
                    }
                } else {
                    Text("This server has no libraries you can see.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 300)
        } else {
            if model.libraries.count > 1 {
                libraryPicker
            }
            if let message = model.errorMessage {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 20)
            }
            if !model.continueListening.isEmpty {
                shelf
            }
            grid
        }
    }

    private var libraryPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.libraries) { library in
                    let selected = library.id == model.selectedID
                    Button {
                        Task { await model.select(library.id) }
                    } label: {
                        Text(library.name)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 36)
                            .foregroundStyle(selected ? Theme.background : Theme.text)
                            .background(selected ? Theme.text : .clear, in: .capsule)
                            .overlay(Capsule().strokeBorder(selected ? Theme.text : Theme.hairline))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 2)
        }
    }

    private var shelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(model.selectedLibrary?.mediaType == .podcast ? "In progress" : "Continue listening")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(model.continueListening) { item in
                        NavigationLink(value: item) {
                            ShelfTile(item: item, client: client, progress: model.progress(for: item))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(model.selectedLibrary?.mediaType == .podcast ? "Shows" : "All books")
                Spacer()
                Text("Newest first")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
                    .padding(.trailing, 20)
            }
            if model.items.isEmpty && !model.isLoading {
                Text("Nothing in this library yet.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 20)
            }
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(model.items) { item in
                    NavigationLink(value: item) {
                        CoverView(item: item, client: client)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if item.mediaType == .book { QueueActions(item: item) }
                    }
                    .accessibilityLabel([item.title, item.author].compactMap(\.self).joined(separator: ", "))
                    .task { await model.loadMore(after: item) }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

extension View {
    /// Book and podcast screens for `NavigationLink(value: LibraryItem)`.
    func libraryDestinations(client: APIClient) -> some View {
        navigationDestination(for: LibraryItem.self) { item in
            switch item.mediaType {
            case .book: BookDetailView(client: client, item: item)
            case .podcast: PodcastDetailView(client: client, item: item)
            }
        }
    }
}

/// A Continue Listening tile: cover, progress and time left.
private struct ShelfTile: View {
    let item: LibraryItem
    let client: APIClient
    let progress: MediaProgress?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CoverView(item: item, client: client)
            if let progress {
                ProgressBar(fraction: progress.progress)
                Text(Format.duration(progress.remaining) + " left")
                    .font(.caption)
                    .foregroundStyle(Theme.secondary)
            }
            if let episode = item.recentEpisode {
                Text(episode.title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(2)
            }
        }
        .frame(width: 124)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [item.recentEpisode?.title, item.title].compactMap(\.self)
        if let progress { parts.append(Format.duration(progress.remaining) + " left") }
        return parts.joined(separator: ", ")
    }
}

struct SectionTitle: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.title3.weight(.bold))
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 20)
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

struct RetryMessage: View {
    let message: String
    let retry: () async -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
            Button("Try again") { Task { await retry() } }
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
        .padding(.horizontal, 40)
    }
}

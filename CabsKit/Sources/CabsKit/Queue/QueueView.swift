import SwiftUI

/// Queue tab: what's playing, then what plays next, in order. Whatever is in progress on the
/// server is here too, and all of it is kept downloaded. Tap an entry for its actions, drag to
/// reorder, swipe to remove.
struct QueueView: View {
    let client: APIClient
    /// Brings the Queue in line with the server and returns its progress (`Session.syncQueue`).
    let sync: () async -> [ProgressKey: MediaProgress]?

    @Environment(Player.self) private var player
    @State private var progress: [ProgressKey: MediaProgress] = [:]
    /// The book or podcast whose screen the row's chevron opened.
    @State private var opened: LibraryItem?
    /// The entry whose actions are showing.
    @State private var expanded: ProgressKey?

    private var queue: QueueStore { player.queue }

    var body: some View {
        NavigationStack {
            List {
                if !queue.entries.isEmpty {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                        .listRowBackground(Theme.background)
                        .listRowSeparator(.hidden)
                    let rows = EntryListRow.rows(for: queue.entries, expanded: expanded)
                    ForEach(rows) { row in
                        let entry = row.entry
                        if row.isActions {
                            RowActionBar(actions: actions(for: entry))
                                .listRowBackground(Theme.background)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 10, trailing: 14))
                                .moveDisabled(true)
                                .deleteDisabled(true)
                        } else {
                            QueueRow(
                                entry: entry, client: client, isLoaded: player.currentKey == entry.id, isPlaying: player.isPlaying,
                                download: player.downloads.state(of: entry.id), remaining: remaining(entry), fraction: fraction(entry),
                                isExpanded: expanded == entry.id,
                                toggle: { withAnimation(.snappy(duration: 0.25)) { expanded = expanded == entry.id ? nil : entry.id } },
                                open: { opened = entry.item }
                            )
                            .listRowBackground(Theme.background)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 14))
                            .swipeActions {
                                Button("Remove", role: .destructive) { remove(entry) }
                            }
                        }
                    }
                    .onMove { source, destination in
                        queue.move(
                            fromOffsets: IndexSet(source.filter { !rows[$0].isActions }.map { EntryListRow.entryOffset(of: $0, in: rows) }),
                            toOffset: EntryListRow.entryOffset(of: destination, in: rows)
                        )
                    }
                    .onDelete { offsets in offsets.filter { !rows[$0].isActions }.map { rows[$0].entry }.forEach(remove) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .overlay {
                if queue.entries.isEmpty {
                    ContentUnavailableView(
                        "Nothing up next", systemImage: "list.bullet",
                        description: Text("Books and episodes you've started show up here. Choose Play Next or Play Last to add more.")
                    )
                }
            }
            .navigationTitle("Queue")
            .navigationDestination(item: $opened) { LibraryItemScreen(item: $0, client: client) }
            .libraryDestinations(client: client)
            .toolbar {
                #if os(iOS)
                if !queue.entries.isEmpty {
                    ToolbarItem(placement: .primaryAction) { EditButton() }
                }
                #endif
            }
            .task { await refreshProgress() }
            .refreshable { await refreshProgress() }
        }
    }

    /// Castro's row of buttons under a tapped entry: Play, Remove and More. Castro also has a
    /// star and a folder there; Audiobookshelf has nothing to back them.
    private func actions(for entry: MediaEntry) -> [RowActionBar.Action] {
        let isLoaded = player.currentKey == entry.id
        let pauses = isLoaded && player.isPlaying
        return [
            .init(pauses ? "Pause" : "Play", pauses ? "pause.fill" : "play.fill") {
                collapse()
                if isLoaded {
                    player.togglePlayPause()
                } else {
                    Task { await player.play(entry.item, episode: entry.episode) }
                }
            },
            .init("Remove from Queue", "xmark") { remove(entry) },
            .init("More", "ellipsis", menu: [
                .init("Play Next", "text.line.first.and.arrowtriangle.forward") {
                    collapse()
                    withAnimation { queue.add(entry.item, episode: entry.episode, at: .next, playing: player.currentKey) }
                },
                .init("Play Last", "text.line.last.and.arrowtriangle.forward") {
                    collapse()
                    withAnimation { queue.add(entry.item, episode: entry.episode, at: .last) }
                },
            ]),
        ]
    }

    private func collapse() {
        withAnimation(.snappy(duration: 0.25)) { expanded = nil }
    }

    private func remove(_ entry: MediaEntry) {
        withAnimation(.snappy(duration: 0.25)) {
            if expanded == entry.id { expanded = nil }
            player.removeFromQueue(entry.id)
        }
    }

    private var summary: String {
        let count = queue.entries.count
        let total = queue.entries.compactMap(remaining).reduce(0, +)
        return (count == 1 ? "1 item" : "\(count) items") + (total > 0 ? " · \(Format.duration(total))" : "")
    }

    /// Seconds left: live for what's loaded, else from the server's saved progress.
    private func remaining(_ entry: MediaEntry) -> Double? {
        if player.currentKey == entry.id { return max(player.duration - player.currentTime, 0) }
        if let saved = progress[entry.id] { return saved.remaining }
        return entry.duration
    }

    private func fraction(_ entry: MediaEntry) -> Double? {
        if player.currentKey == entry.id, player.duration > 0 { return player.currentTime / player.duration }
        guard let saved = progress[entry.id], saved.currentTime > 0 else { return nil }
        return saved.progress
    }

    private func refreshProgress() async {
        if let fresh = await sync() { progress = fresh }
    }
}

/// One card of the Queue, after Castro's: cover, title, time left and date, and how far along
/// it is as the card's own fill. Tapping it shows its actions; the chevron opens the book or
/// podcast. The cover tells whether it is on the device yet.
private struct QueueRow: View {
    let entry: MediaEntry
    let client: APIClient
    let isLoaded: Bool
    let isPlaying: Bool
    let download: DownloadManager.State
    let remaining: Double?
    let fraction: Double?
    let isExpanded: Bool
    let toggle: () -> Void
    let open: () -> Void

    private static let coverSide: CGFloat = 72

    var body: some View {
        HStack(spacing: 12) {
            Button(action: toggle) {
                HStack(spacing: 14) {
                    cover
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.title)
                            .font(.headline)
                            .foregroundStyle(Theme.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel([entry.title, entry.subtitle].compactMap(\.self).joined(separator: ", "))
            .accessibilityHint(isExpanded ? "Hides actions" : "Shows actions")

            DetailsButton(title: entry.title, action: open)
        }
        .padding(12)
        .background {
            GeometryReader { geometry in
                Theme.raised.frame(width: geometry.size.width * min(max(fraction ?? 0, 0), 1))
            }
        }
        .background(Theme.surface)
        .clipShape(.rect(cornerRadius: 18))
    }

    private var cover: some View {
        CoverView(item: entry.item, client: client, pixelWidth: 300, cornerRadius: 8)
            .frame(width: Self.coverSide, height: Self.coverSide)
            .overlay {
                if case .downloading(let fraction) = download {
                    Text(Format.percent(fraction))
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black.opacity(0.55))
                        .accessibilityLabel("Downloading, \(Format.percent(fraction))")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                switch download {
                case .done: corner("arrow.down")
                case .failed: corner("exclamationmark")
                case .none, .downloading: EmptyView()
                }
            }
            .clipShape(.rect(cornerRadius: 8))
            .overlay(alignment: .topLeading) {
                if isLoaded {
                    Image(systemName: isPlaying ? "waveform" : "pause.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 22, height: 22)
                        .background(Theme.accent, in: .circle)
                        .offset(x: -5, y: -5)
                        .accessibilityHidden(true)
                }
            }
    }

    /// Castro's mark in the cover's corner: downloaded, or a download that failed.
    private func corner(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(.white)
            .padding(3)
            .frame(width: 26, height: 26, alignment: .bottomTrailing)
            .background(.black, in: CornerTriangle())
            .accessibilityHidden(true)
    }

    /// "21m remaining • Yesterday" for an episode, "7h 02m • Jane Austen" for a book not yet started.
    private var detail: String {
        let time = remaining.map { Format.duration($0) + (fraction != nil ? " remaining" : "") }
        return [time, entry.origin].compactMap(\.self).joined(separator: " • ")
    }
}

/// The bottom trailing half of a square.
private struct CornerTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Play Next / Play Last for a book or an episode, for menus and context menus.
struct QueueActions: View {
    let item: LibraryItem
    var episode: Episode?

    @Environment(Player.self) private var player

    var body: some View {
        Button {
            player.queue.add(item, episode: episode, at: .next, playing: player.currentKey)
        } label: {
            Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            player.queue.add(item, episode: episode, at: .last, playing: player.currentKey)
        } label: {
            Label("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        if player.queue.contains(item, episode: episode), player.currentKey != ProgressKey(itemID: item.id, episodeID: episode?.id) {
            Button(role: .destructive) {
                player.removeFromQueue(ProgressKey(itemID: item.id, episodeID: episode?.id))
            } label: {
                Label("Remove from Queue", systemImage: "minus.circle")
            }
        }
    }
}

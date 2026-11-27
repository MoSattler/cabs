import SwiftUI

/// Inbox tab: new books and episodes, laid out after Castro's. Tap one to open its actions:
/// Play, Play Next, Play Last, Archive. Every triage can be undone for a few seconds.
struct InboxView: View {
    let client: APIClient
    let refresh: () async -> Void

    @Environment(Player.self) private var player
    @Environment(InboxStore.self) private var inbox
    @State private var expanded: ProgressKey?
    /// The book or podcast whose screen the row's chevron opened.
    @State private var opened: LibraryItem?
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?

    var body: some View {
        let entries = inbox.visibleEntries(hiding: player.queue)
        NavigationStack {
            List {
                if !entries.isEmpty {
                    Text(entries.count == 1 ? "1 new · tap or swipe to triage" : "\(entries.count) new · tap or swipe to triage")
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                        .listRowBackground(Theme.background)
                        .listRowSeparator(.hidden)
                }
                ForEach(EntryListRow.rows(for: entries, expanded: expanded)) { row in
                    let entry = row.entry
                    if row.isActions {
                        RowActionBar(actions: actions(for: entry))
                            .listRowBackground(Theme.background)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 10, trailing: 14))
                    } else {
                        InboxRow(
                            entry: entry, client: client, isExpanded: expanded == entry.id,
                            toggle: { withAnimation(.snappy(duration: 0.25)) { expanded = expanded == entry.id ? nil : entry.id } },
                            open: { opened = entry.item }
                        )
                        .listRowBackground(Theme.background)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 2, leading: 14, bottom: 2, trailing: 14))
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button { act(.playNext, on: entry) } label: {
                                Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
                            }
                            .tint(Color(hex: 0xB26A00))
                            Button { act(.playLast, on: entry) } label: {
                                Label("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward")
                            }
                            .tint(Color(hex: 0x2F5F8F))
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button { act(.archive, on: entry) } label: {
                                Label("Archive", systemImage: "archivebox")
                            }
                            .tint(Color(hex: 0x4A4E57))
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "Inbox zero", systemImage: "tray",
                        description: Text("New episodes from your podcasts and books added to your libraries show up here.")
                    )
                }
            }
            .refreshable { await refresh() }
            .navigationTitle("Inbox")
            .navigationDestination(item: $opened) { LibraryItemScreen(item: $0, client: client) }
            .libraryDestinations(client: client)
            .toolbar {
                if !entries.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Archive All") {
                            let count = entries.count
                            inbox.archiveAll()
                            showToast(count == 1 ? "Archived 1 item" : "Archived \(count) items")
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) { toastView }
        }
    }

    enum Action { case play, playNext, playLast, archive }

    private func actions(for entry: MediaEntry) -> [RowActionBar.Action] {
        [
            .init("Play", "play.fill") { act(.play, on: entry) },
            .init("Play Next", "text.line.first.and.arrowtriangle.forward") { act(.playNext, on: entry) },
            .init("Play Last", "text.line.last.and.arrowtriangle.forward") { act(.playLast, on: entry) },
            .init("Archive", "xmark") { act(.archive, on: entry) },
        ]
    }

    private func act(_ action: Action, on entry: MediaEntry) {
        // The entry and its actions leave the list together, in one movement.
        withAnimation(.snappy(duration: 0.25)) {
            expanded = nil
            switch action {
            case .play:
                inbox.remove(entry.id)
                Task { await player.play(entry.item, episode: entry.episode) }
            case .playNext:
                inbox.queue(entry, at: .next, in: player.queue, playing: player.currentKey)
            case .playLast:
                inbox.queue(entry, at: .last, in: player.queue, playing: player.currentKey)
            case .archive:
                inbox.archive(entry)
            }
        }
        switch action {
        case .play: break
        case .playNext: showToast("Playing next: \(entry.title)")
        case .playLast: showToast("Added to the end of the Queue")
        case .archive: showToast("Archived \(entry.title)")
        }
    }

    private func showToast(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { toast = nil }
        }
    }

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            HStack(spacing: 12) {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("Undo") {
                    inbox.undo(in: player.queue)
                    toastTask?.cancel()
                    self.toast = nil
                }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color(hex: 0x8A4B00))
                .frame(minWidth: 44, minHeight: 40)
                .buttonStyle(.plain)
            }
            .foregroundStyle(Theme.background)
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(minHeight: 48)
            .background(Theme.text, in: .rect(cornerRadius: 12))
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

/// One entry of the Inbox, after Castro's: cover, title, length and date, and the start of
/// its description. Tapping it shows its actions; the chevron opens the book or podcast.
private struct InboxRow: View {
    let entry: MediaEntry
    let client: APIClient
    let isExpanded: Bool
    let toggle: () -> Void
    let open: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: toggle) {
                    HStack(alignment: .top, spacing: 14) {
                        CoverView(item: entry.item, client: client, pixelWidth: 300, cornerRadius: 8)
                            .frame(width: 72, height: 72)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.title)
                                .font(.headline)
                                .foregroundStyle(Theme.text)
                                .lineLimit(2)
                            Text(meta)
                                .font(.subheadline)
                                .foregroundStyle(Theme.tertiary)
                                .lineLimit(1)
                            DescriptionText(plain: entry.item.media.metadata.descriptionPlain.flatMap { entry.episode == nil ? $0 : nil }, html: entry.episode?.description ?? entry.item.media.metadata.description)
                                .font(.subheadline)
                                .foregroundStyle(Theme.secondary)
                                .lineLimit(2)
                        }
                        .multilineTextAlignment(.leading)
                        // Opening the actions must not squeeze the title back to one line.
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(isExpanded ? "Hides actions" : "Shows actions")

                DetailsButton(title: entry.title, action: open)
            }
            .padding(12)
            .background(isExpanded ? Theme.surface : .clear, in: .rect(cornerRadius: 18))
        }
    }

    /// "47m • Today" for an episode, "7h 02m • Jane Austen" for a book.
    private var meta: String {
        [entry.duration.map(Format.duration), entry.origin].compactMap(\.self).joined(separator: " • ")
    }
}

extension InboxStore {
    /// Entries not already queued some other way (from the Library, say) since the last refresh.
    func visibleEntries(hiding queue: QueueStore) -> [MediaEntry] {
        entries.filter { !queue.contains($0.id) }
    }
}

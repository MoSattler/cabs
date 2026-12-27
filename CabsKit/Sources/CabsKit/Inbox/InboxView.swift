import SwiftUI

/// Inbox tab: new books and episodes, laid out after Castro's. Tap one to open its actions:
/// Play, Play Next, Play Last, Mark as Played, Archive. Each takes it out of the Inbox and opens
/// the next one's actions. Every triage can be undone for a few seconds.
struct InboxView: View {
    let client: APIClient
    let refresh: () async -> Void

    @Environment(Player.self) private var player
    @Environment(InboxStore.self) private var inbox
    @State private var expanded: ProgressKey?
    /// The entry opened by triaging the one above it.
    @State private var advanced: ProgressKey?
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?

    var body: some View {
        let entries = inbox.visibleEntries(hiding: player.queue)
        TabStack(client: client) {
            List {
                if !entries.isEmpty {
                    Text(entries.count == 1 ? "1 new · tap or swipe to triage" : "\(entries.count) new · tap or swipe to triage")
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                        .contentTransition(.numericText(value: Double(entries.count)))
                        .listRowBackground(Theme.background)
                        .listRowSeparator(.hidden)
                }
                ForEach(entries, id: \.id) { entry in
                    EntryRow(
                        entry: entry, client: client, isExpanded: expanded == entry.id,
                        actions: expanded == entry.id ? actions(for: entry) : [],
                        actionsPopIn: advanced != entry.id,
                        toggle: {
                            advanced = nil
                            expanded = expanded == entry.id ? nil : entry.id
                        }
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
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView(
                        "Inbox zero", systemImage: "tray",
                        description: Text("New episodes from your podcasts and books added to your libraries show up here.")
                    )
                    // Once the last entry has gone, not on top of it.
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.25)), removal: .identity))
                }
            }
            .refreshable { await refresh() }
            // Each time the tab is opened: what is known shows at once, what is new follows.
            .task { await refresh() }
            .navigationTitle("Inbox")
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

    enum Action { case play, playNext, playLast, markPlayed, archive }

    private func actions(for entry: MediaEntry) -> [RowActionBar.Action] {
        [
            .init("Play", "play.fill") { act(.play, on: entry) },
            .init("Play Next", "text.line.first.and.arrowtriangle.forward") { act(.playNext, on: entry) },
            .init("Play Last", "text.line.last.and.arrowtriangle.forward") { act(.playLast, on: entry) },
            .init("Mark as Played", "checkmark") { act(.markPlayed, on: entry) },
            .init("Archive", "xmark") { act(.archive, on: entry) },
        ]
    }

    private func act(_ action: Action, on entry: MediaEntry) {
        // Triaging the open entry opens the one below it in its place at once, its actions under
        // the finger, so the next triage can follow without waiting.
        let entries = inbox.visibleEntries(hiding: player.queue)
        let next = expanded == entry.id
            ? entries.firstIndex { $0.id == entry.id }.flatMap { entries.indices.contains($0 + 1) ? entries[$0 + 1].id : nil }
            : nil
        withAnimation(next == nil ? .snappy(duration: 0.25) : nil) {
            expanded = next
            advanced = next
            switch action {
            case .play:
                inbox.remove(entry.id)
                Task { await player.play(entry.item, episode: entry.episode) }
            case .playNext:
                inbox.queue(entry, at: .next, in: player.queue, playing: player.currentKey)
            case .playLast:
                inbox.queue(entry, at: .last, in: player.queue, playing: player.currentKey)
            case .markPlayed:
                inbox.remove(entry.id)
                player.markPlayed(entry.id)
            case .archive:
                inbox.archive(entry)
            }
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

extension InboxStore {
    /// Entries not already queued some other way (from the Library, say) since the last refresh.
    func visibleEntries(hiding queue: QueueStore) -> [MediaEntry] {
        entries.filter { !queue.contains($0.id) }
    }
}

import SwiftUI

/// Queue tab: what's playing, then what plays next, in order. Tap to play, drag to reorder,
/// swipe to remove.
struct QueueView: View {
    let client: APIClient

    @Environment(Player.self) private var player
    @State private var progress: [ProgressKey: MediaProgress] = [:]

    private var queue: QueueStore { player.queue }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                ScreenTitle("Queue") {
                    if !queue.entries.isEmpty { editButton }
                }
                if queue.entries.isEmpty {
                    EmptyStateView(
                        title: nil,
                        symbol: "list.bullet",
                        heading: "Nothing up next",
                        message: "Choose Play Next or Play Last on a book or episode to line it up here."
                    )
                } else {
                    Text(summary)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 6)
                    List {
                        ForEach(queue.entries) { entry in
                            QueueRow(entry: entry, client: client, isLoaded: player.currentKey == entry.id, isPlaying: player.isPlaying, remaining: remaining(entry), fraction: fraction(entry)) {
                                if player.currentKey == entry.id {
                                    player.togglePlayPause()
                                } else {
                                    Task { await player.play(entry.item, episode: entry.episode) }
                                }
                            }
                            .listRowBackground(Theme.background)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
                            .swipeActions {
                                Button("Remove", role: .destructive) { queue.remove(entry.id) }
                            }
                        }
                        .onMove { queue.move(fromOffsets: $0, toOffset: $1) }
                        .onDelete { queue.remove(atOffsets: $0) }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .screenBackground()
            .hidesNavigationBar()
            .task { await refreshProgress() }
            .refreshable { await refreshProgress() }
        }
    }

    @ViewBuilder
    private var editButton: some View {
        #if os(iOS)
        EditButton()
            .font(.system(size: 16, weight: .semibold))
            .frame(minHeight: 44)
        #endif
    }

    private var summary: String {
        let count = queue.entries.count
        let total = queue.entries.compactMap(remaining).reduce(0, +)
        return (count == 1 ? "1 item" : "\(count) items") + (total > 0 ? " · \(Format.duration(total))" : "")
    }

    /// Seconds left: live for what's loaded, else from the server's saved progress.
    private func remaining(_ entry: QueueEntry) -> Double? {
        if player.currentKey == entry.id { return max(player.duration - player.currentTime, 0) }
        if let saved = progress[entry.id] { return saved.remaining }
        return entry.duration
    }

    private func fraction(_ entry: QueueEntry) -> Double? {
        if player.currentKey == entry.id, player.duration > 0 { return player.currentTime / player.duration }
        guard let saved = progress[entry.id], saved.currentTime > 0 else { return nil }
        return saved.progress
    }

    private func refreshProgress() async {
        guard let fresh = try? await client.mediaProgress() else { return }
        progress = fresh
        queue.removeFinished(fresh.filter { $0.key != player.currentKey })
    }
}

private struct QueueRow: View {
    let entry: QueueEntry
    let client: APIClient
    let isLoaded: Bool
    let isPlaying: Bool
    let remaining: Double?
    let fraction: Double?
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            HStack(spacing: 12) {
                CoverView(item: entry.item, client: client, pixelWidth: 200, cornerRadius: 8)
                    .frame(width: 56, height: 56)
                    .overlay {
                        if isLoaded {
                            Image(systemName: isPlaying ? "waveform" : "pause.fill")
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(Theme.text)
                                .frame(width: 56, height: 56)
                                .background(.black.opacity(0.45), in: .rect(cornerRadius: 8))
                        }
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isLoaded ? Theme.accent : Theme.text)
                        .lineLimit(1)
                    Text([entry.subtitle, remaining.map { Format.duration($0) + (fraction != nil ? " left" : "") }].compactMap(\.self).joined(separator: " · "))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                    if let fraction {
                        ProgressBar(fraction: fraction).frame(width: 120)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel([entry.title, entry.subtitle].compactMap(\.self).joined(separator: ", "))
        .accessibilityHint(isLoaded ? (isPlaying ? "Pauses" : "Resumes") : "Plays now")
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
                player.queue.remove(ProgressKey(itemID: item.id, episodeID: episode?.id))
            } label: {
                Label("Remove from Queue", systemImage: "minus.circle")
            }
        }
    }
}

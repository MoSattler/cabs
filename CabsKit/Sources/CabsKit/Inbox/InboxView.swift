import SwiftUI

/// Inbox tab: new books and episodes. Tap one to open its actions: Play, Play Next,
/// Play Last, Archive. Every triage can be undone for a few seconds.
struct InboxView: View {
    let client: APIClient
    let refresh: () async -> Void

    @Environment(Player.self) private var player
    @Environment(InboxStore.self) private var inbox
    @State private var expanded: ProgressKey?
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?

    var body: some View {
        let entries = inbox.visibleEntries(hiding: player.queue)
        VStack(alignment: .leading, spacing: 0) {
            ScreenTitle("Inbox") {
                if !entries.isEmpty {
                    Button("Archive all") {
                        let count = entries.count
                        inbox.archiveAll()
                        showToast(count == 1 ? "Archived 1 item" : "Archived \(count) items")
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(Theme.raised, in: .capsule)
                    .buttonStyle(.plain)
                }
            }
            if entries.isEmpty {
                ScrollView {
                    EmptyStateView(
                        title: nil,
                        symbol: "tray",
                        heading: "Inbox zero",
                        message: "New episodes from your podcasts and books added to your libraries show up here."
                    )
                    .frame(minHeight: 480)
                }
                .refreshable { await refresh() }
            } else {
                Text(entries.count == 1 ? "1 new · tap to triage" : "\(entries.count) new · tap to triage")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
                List(entries) { entry in
                    InboxRow(entry: entry, client: client, isExpanded: expanded == entry.id, toggle: {
                        withAnimation(.snappy(duration: 0.2)) { expanded = expanded == entry.id ? nil : entry.id }
                    }, act: { act($0, on: entry) })
                    .listRowBackground(Theme.background)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable { await refresh() }
            }
        }
        .screenBackground()
        .overlay(alignment: .bottom) { toastView }
    }

    enum Action { case play, playNext, playLast, archive }

    private func act(_ action: Action, on entry: MediaEntry) {
        expanded = nil
        switch action {
        case .play:
            inbox.remove(entry.id)
            Task { await player.play(entry.item, episode: entry.episode) }
        case .playNext:
            inbox.queue(entry, at: .next, in: player.queue, playing: player.currentKey)
            showToast("Playing next: \(entry.title)")
        case .playLast:
            inbox.queue(entry, at: .last, in: player.queue, playing: player.currentKey)
            showToast("Added to the end of the Queue")
        case .archive:
            inbox.archive(entry)
            showToast("Archived \(entry.title)")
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
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("Undo") {
                    inbox.undo(in: player.queue)
                    toastTask?.cancel()
                    self.toast = nil
                }
                .font(.system(size: 14, weight: .bold))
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

private struct InboxRow: View {
    let entry: MediaEntry
    let client: APIClient
    let isExpanded: Bool
    let toggle: () -> Void
    let act: (InboxView.Action) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 12) {
                    CoverView(item: entry.item, client: client, pixelWidth: 200, cornerRadius: 8)
                        .frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            if entry.episode == nil {
                                Text("BOOK")
                                    .font(.system(size: 11, weight: .semibold))
                                    .tracking(0.4)
                                    .foregroundStyle(Color(hex: 0x6CB4FF))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(hex: 0x2B4A6B)))
                            }
                            Text(entry.title)
                                .font(.system(size: 16, weight: .semibold))
                                .lineLimit(1)
                        }
                        Text(meta)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Hides actions" : "Shows actions")

            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    if let blurb {
                        Text(blurb)
                            .font(.system(size: 13))
                            .lineSpacing(2)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(3)
                    }
                    HStack(spacing: 8) {
                        actionButton("Play", "play.fill", .play, primary: true)
                        actionButton("Play Next", "text.line.first.and.arrowtriangle.forward", .playNext)
                        actionButton("Play Last", "text.line.last.and.arrowtriangle.forward", .playLast)
                        actionButton("Archive", "archivebox", .archive)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
        .background(isExpanded ? Theme.surface : .clear, in: .rect(cornerRadius: 14))
    }

    private var meta: String {
        let added = (entry.episode?.addedAt ?? entry.item.addedAt).map { Format.day(Date(timeIntervalSince1970: $0 / 1000)) }
        return [entry.subtitle, added, entry.duration.map(Format.duration)].compactMap(\.self).joined(separator: " · ")
    }

    private var blurb: String? {
        (entry.episode?.description ?? entry.item.media.metadata.description).map(Format.plainText).flatMap(\.nonEmpty)
    }

    private func actionButton(_ title: String, _ symbol: String, _ action: InboxView.Action, primary: Bool = false) -> some View {
        Button { act(action) } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(primary ? Theme.onAccent : Theme.text)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(primary ? Theme.accent : Theme.hairline, in: .rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }
}

extension InboxStore {
    /// Entries not already queued some other way (from the Library, say) since the last refresh.
    func visibleEntries(hiding queue: QueueStore) -> [MediaEntry] {
        entries.filter { !queue.contains($0.id) }
    }
}

/// Where a podcast's new episodes go, on the podcast screen.
struct EpisodeRoutePicker: View {
    let podcastID: String

    @Environment(InboxStore.self) private var inbox

    var body: some View {
        let route = inbox.route(for: podcastID)
        VStack(alignment: .leading, spacing: 10) {
            Text("New episodes go to")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.secondary)
            Picker("New episodes go to", selection: Binding(get: { route }, set: { inbox.setRoute($0, for: podcastID) })) {
                Text("Inbox").tag(InboxStore.Route.inbox)
                Text("Queue").tag(InboxStore.Route.queue)
                Text("Archive").tag(InboxStore.Route.archive)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(help(route))
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondary)
        }
        .padding(14)
        .background(Theme.surface, in: .rect(cornerRadius: 16))
    }

    private func help(_ route: InboxStore.Route) -> String {
        switch route {
        case .inbox: "New episodes wait in the Inbox until you queue or archive them."
        case .queue: "New episodes skip the Inbox and go to the end of your Queue."
        case .archive: "New episodes are archived. Find them here whenever you want one."
        }
    }
}

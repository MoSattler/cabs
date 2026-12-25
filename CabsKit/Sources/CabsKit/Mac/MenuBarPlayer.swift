#if os(macOS)
import SwiftUI

/// What opens from the Mac's menu bar: the player on top, the Queue or the Inbox below it, and
/// the way to the rest of Cabs.
struct MenuBarPlayer: View {
    let app: AppModel

    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            switch app.phase {
            case .restoring:
                ProgressView()
                    .controlSize(.small)
                    .padding(32)
            case .signedOut(let notice):
                VStack(spacing: 14) {
                    Text(notice ?? "Sign in to your Audiobookshelf server to listen.")
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                    Button("Sign In…", action: openCabs)
                        .buttonStyle(.borderedProminent)
                }
                .padding(28)
            case .signedIn(let session):
                MenuBarSession(session: session)
                    .environment(session.player)
                    .environment(session.inbox)
                    .id(session.id)
            }
            Divider().overlay(Theme.hairline)
            footer
        }
        .frame(width: 340)
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
    }

    private var footer: some View {
        HStack {
            Button("Open Cabs", action: openCabs)
                .buttonStyle(.plain)
                .fontWeight(.semibold)
                .foregroundStyle(Theme.accent)
            Spacer()
            Menu {
                Button("Settings…") { leave { openSettings() } }
                Divider()
                Button("Quit Cabs") { NSApplication.shared.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis.circle").accessibilityLabel("More")
            }
            .menuAsLabel()
            .foregroundStyle(Theme.secondary)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
    }

    private func openCabs() {
        leave { openWindow(id: MacScenes.windowID) }
    }

    /// Closes the player for one of the app's windows, which it would otherwise cover.
    private func leave(to open: () -> Void) {
        dismiss()
        open()
        NSApplication.shared.activate()
    }
}

private struct MenuBarSession: View {
    let session: Session

    @Environment(Player.self) private var player
    @Environment(InboxStore.self) private var inbox
    @State private var scrub = Scrubbing()
    @State private var progress: [ProgressKey: MediaProgress] = [:]
    @State private var list = List.queue

    private enum List { case queue, inbox }

    var body: some View {
        let queued = player.queue.entries
        let new = inbox.visibleEntries(hiding: player.queue)
        VStack(spacing: 0) {
            Group {
                if let loaded = player.loaded, let timeline = player.timeline {
                    playing(loaded, timeline: timeline)
                } else if let first = queued.first {
                    ready(first)
                } else {
                    Text("Nothing in the Queue yet")
                        .foregroundStyle(Theme.secondary)
                        .padding(.vertical, 12)
                }
            }
            .padding(16)

            if let message = player.errorMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .bottom], 16)
            }

            Divider().overlay(Theme.hairline)

            Picker("List", selection: $list) {
                Text("Queue").tag(List.queue)
                Text(new.isEmpty ? "Inbox" : "Inbox (\(new.count))").tag(List.inbox)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            ScrollView {
                LazyVStack(spacing: 0) {
                    switch list {
                    case .queue:
                        // The first entry is the one above.
                        ForEach(queued.dropFirst()) { entry in
                            MenuBarRow(entry: entry, detail: detail(entry), client: session.client) { play(entry) } actions: { queueActions(entry) }
                        }
                    case .inbox:
                        ForEach(new) { entry in
                            MenuBarRow(entry: entry, detail: detail(entry), client: session.client) { playNew(entry) } actions: { inboxActions(entry) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .frame(height: 260)
            .overlay {
                if list == .queue ? queued.count < 2 : new.isEmpty {
                    Text(list == .queue ? "Nothing up next" : "Inbox zero")
                        .foregroundStyle(Theme.secondary)
                }
            }
        }
        .task { await session.refresh() }
        .task { if let fresh = await session.syncQueue() { progress = fresh } }
    }

    // MARK: The player

    private func playing(_ loaded: Player.Loaded, timeline: Timeline) -> some View {
        VStack(spacing: 14) {
            heading(title: loaded.title, subtitle: loaded.isEpisode ? loaded.item.title : loaded.author) {
                CoverView(item: loaded.item, client: session.client, pixelWidth: 300, cornerRadius: 8, episodeID: loaded.key.episodeID)
            } extra: {
                if let chapter = timeline.chapter(at: scrub.time ?? player.currentTime) {
                    chapterMenu(chapter, timeline: timeline)
                }
            }
            PositionScrubber(timeline: timeline, scrub: $scrub)
            HStack {
                speedMenu
                Spacer()
                skipButton("gobackward.\(Int(player.skipBackSeconds))", "Back \(Int(player.skipBackSeconds)) seconds", by: -player.skipBackSeconds)
                Spacer()
                playButton(player.isPlaying ? "Pause" : "Play", isPlaying: player.isPlaying, isLoading: player.isAwaitingAudio, action: player.togglePlayPause)
                Spacer()
                skipButton("goforward.\(Int(player.skipForwardSeconds))", "Forward \(Int(player.skipForwardSeconds)) seconds", by: player.skipForwardSeconds)
                Spacer()
                sleepMenu(hasChapters: !timeline.chapters.isEmpty)
            }
            if player.sleepTimer != .off {
                SleepCaption(timer: player.sleepTimer)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(Theme.secondary)
            }
        }
    }

    /// Nothing loaded yet: the Queue's first entry, ready to play.
    private func ready(_ entry: MediaEntry) -> some View {
        HStack(spacing: 12) {
            heading(title: entry.title, subtitle: entry.subtitle) {
                CoverView(item: entry.item, client: session.client, pixelWidth: 300, cornerRadius: 8, episodeID: entry.episode?.id, episode: entry.episode)
            } extra: {
                EmptyView()
            }
            playButton("Play", isPlaying: false, isLoading: player.loadingKey == entry.id) { play(entry) }
        }
    }

    private func heading(title: String, subtitle: String?, @ViewBuilder cover: () -> some View, @ViewBuilder extra: () -> some View) -> some View {
        HStack(spacing: 12) {
            cover().frame(width: 68, height: 68)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.title3.weight(.bold))
                    .lineLimit(2)
                if let subtitle {
                    Text(subtitle)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                extra()
            }
            Spacer(minLength: 0)
        }
    }

    private func chapterMenu(_ chapter: Chapter, timeline: Timeline) -> some View {
        Menu {
            Picker("Chapters", selection: Binding(get: { chapter.id }, set: { id in
                guard let chosen = timeline.chapters.first(where: { $0.id == id }) else { return }
                Task { await player.seek(to: chosen.start) }
            })) {
                ForEach(timeline.chapters) { Text($0.title).tag($0.id) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Text(chapter.title).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
        }
        .menuAsLabel()
        .foregroundStyle(Theme.accent)
        .accessibilityLabel("Chapters, \(chapter.title)")
    }

    private var speedMenu: some View {
        Menu(Format.rate(player.rate)) {
            Picker("Speed", selection: Binding(get: { Player.nearestSpeed(to: player.rate) }, set: { player.chooseRate($0) })) {
                ForEach(Player.speeds, id: \.self) { Text(Format.rate($0)).tag($0) }
            }
            .pickerStyle(.inline)
        }
        .menuAsLabel()
        .frame(width: 40)
        .accessibilityLabel("Speed, \(Format.rate(player.rate))")
    }

    private func sleepMenu(hasChapters: Bool) -> some View {
        Menu {
            Picker("Sleep timer", selection: Bindable(player).sleepChoice) {
                Text("Off").tag(Player.SleepChoice.off)
                ForEach(Player.SleepChoice.steps, id: \.self) { Text("\($0) minutes").tag(Player.SleepChoice.minutes($0)) }
                if hasChapters { Text("End of chapter").tag(Player.SleepChoice.endOfChapter) }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: player.sleepTimer == .off ? "moon.zzz" : "moon.zzz.fill")
        }
        .menuAsLabel()
        .foregroundStyle(player.sleepTimer == .off ? Theme.text : Theme.accent)
        .frame(width: 40)
        .accessibilityLabel("Sleep timer")
    }

    private func playButton(_ label: String, isPlaying: Bool, isLoading: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 20))
                .foregroundStyle(Theme.onAccent)
                .frame(width: 44, height: 44)
                .background(Theme.accent, in: .circle)
                .overlay { if isLoading { BufferingRing(lineWidth: 2.5).padding(-4) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isLoading ? "Loading" : "")
    }

    private func skipButton(_ symbol: String, _ label: String, by seconds: Double) -> some View {
        Button {
            Task { await player.skip(by: seconds) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: The lists

    /// "7h 02m remaining • Jane Austen", as in the Queue.
    private func detail(_ entry: MediaEntry) -> String {
        let saved = progress[entry.id]
        let time = entry.remaining(after: saved).map { Format.duration($0) + ((saved?.resumeTime ?? 0) > 0 ? " remaining" : "") }
        return [time, entry.origin].compactMap(\.self).joined(separator: " • ")
    }

    private func play(_ entry: MediaEntry) {
        Task { await player.play(entry.item, episode: entry.episode) }
    }

    private func playNew(_ entry: MediaEntry) {
        inbox.remove(entry.id)
        play(entry)
    }

    @ViewBuilder
    private func queueActions(_ entry: MediaEntry) -> some View {
        Button("Play") { play(entry) }
        Button("Mark as Played") { player.markPlayed(entry.id, inQueue: true) }
        Button("Remove from Queue") { player.removeFromQueue(entry.id) }
    }

    @ViewBuilder
    private func inboxActions(_ entry: MediaEntry) -> some View {
        Button("Play") { playNew(entry) }
        Button("Play Next") { inbox.queue(entry, at: .next, in: player.queue, playing: player.currentKey) }
        Button("Play Last") { inbox.queue(entry, at: .last, in: player.queue, playing: player.currentKey) }
        Button("Mark as Played") {
            inbox.remove(entry.id)
            player.markPlayed(entry.id)
        }
        Button("Archive") { inbox.archive(entry) }
    }
}

/// An entry of the Queue or the Inbox: a click plays it, and its menu, also on a right click,
/// has the rest.
private struct MenuBarRow<Actions: View>: View {
    let entry: MediaEntry
    let detail: String
    let client: APIClient
    let play: () -> Void
    @ViewBuilder let actions: Actions

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: play) {
                HStack(spacing: 10) {
                    CoverView(item: entry.item, client: client, pixelWidth: 200, cornerRadius: 6, episodeID: entry.episode?.id, episode: entry.episode)
                        .frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title).fontWeight(.semibold)
                        Text(detail)
                            .font(.callout)
                            .foregroundStyle(Theme.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Plays it")

            Menu { actions } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle()).accessibilityLabel("Actions for \(entry.title)") }
                .menuAsLabel()
                .foregroundStyle(Theme.secondary)
                .fixedSize()
        }
        .padding(8)
        .background(isHovered ? Theme.raised : .clear, in: .rect(cornerRadius: 8))
        .onHover { isHovered = $0 }
        .contextMenu { actions }
    }
}

private extension View {
    /// A menu that looks like its label alone, in the label's own colour.
    func menuAsLabel() -> some View {
        menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    }
}
#endif

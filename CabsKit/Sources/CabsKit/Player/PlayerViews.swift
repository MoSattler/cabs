import SwiftUI

/// The bar above the tab bar while something is loaded: cover, title, play/pause, +30 s.
struct MiniPlayer: View {
    let client: APIClient
    let open: () -> Void

    @Environment(Player.self) private var player

    var body: some View {
        if let loaded = player.loaded {
            let item = loaded.item
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    Button(action: open) {
                        HStack(spacing: 12) {
                            CoverView(item: item, client: client, pixelWidth: 200, cornerRadius: 6)
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(loaded.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(subtitle(loaded))
                                    .font(.footnote)
                                    .foregroundStyle(Theme.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open player, \(loaded.title)")

                    Button(action: player.togglePlayPause) {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 22))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                    Button {
                        Task { await player.skip(by: player.skipForwardSeconds) }
                    } label: {
                        Image(systemName: "goforward.\(Int(player.skipForwardSeconds))")
                            .font(.system(size: 22))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Forward \(Int(player.skipForwardSeconds)) seconds")
                }
                ProgressBar(fraction: player.duration > 0 ? player.currentTime / player.duration : 0, height: 2)
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .background(Theme.raised, in: .rect(cornerRadius: 14))
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
        }
    }

    private func subtitle(_ loaded: Player.Loaded) -> String {
        let left = Format.duration(max(player.duration - player.currentTime, 0)) + " left"
        if loaded.isEpisode { return "\(loaded.item.title) · \(left)" }
        if let chapter = player.currentChapter { return "\(chapter.title) · \(left)" }
        return left
    }
}

extension View {
    /// Keeps the mini player above the tab bar on every tab, and scroll content clear of it.
    func miniPlayerInset(client: APIClient, open: @escaping () -> Void) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            MiniPlayer(client: client, open: open)
        }
    }

    /// Full screen on iPhone; a sheet where there is no full-screen cover.
    @ViewBuilder
    func fullScreen<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented, content: content)
        #else
        sheet(isPresented: isPresented, content: content)
        #endif
    }
}

/// The full player: cover, chapter, scrubber, transport, speed, sleep timer, chapters.
struct PlayerView: View {
    let client: APIClient

    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var scrubTime: Double?
    @State private var showsChapters = false
    @State private var showsBookmarks = false

    var body: some View {
        Group {
            if let loaded = player.loaded, let timeline = player.timeline {
                content(loaded: loaded, timeline: timeline)
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
    }

    private func content(loaded: Player.Loaded, timeline: Timeline) -> some View {
        let time = scrubTime ?? player.currentTime
        let item = loaded.item
        return VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close player")
                Spacer()
                Text(loaded.isEpisode ? item.title.uppercased() : (loaded.isLocal ? "AUDIOBOOK · DOWNLOADED" : "AUDIOBOOK"))
                    .font(.footnote.weight(.semibold))
                    .tracking(0.5)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                Spacer()
                Color.clear.frame(width: 44, height: 44)
            }

            CoverView(item: item, client: client, pixelWidth: 900, cornerRadius: 16)
                .frame(maxWidth: 320)
                .padding(.top, 16)

            VStack(alignment: .leading, spacing: 4) {
                if let chapter = timeline.chapter(at: time), let number = timeline.chapterNumber(at: time) {
                    Text("\(chapter.title) · \(number) of \(timeline.chapters.count)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .lineLimit(1)
                }
                Text(loaded.title)
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                if let author = loaded.author {
                    Text(author)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 24)

            scrubber(timeline: timeline, time: time)
                .padding(.top, 16)

            transport(timeline: timeline)
                .padding(.top, 12)

            Spacer(minLength: 16)

            controls(timeline: timeline)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .sheet(isPresented: $showsChapters) {
            ChapterList(timeline: timeline, current: timeline.chapter(at: player.currentTime)) { chapter in
                Task { await player.seek(to: chapter.start) }
            }
        }
    }

    /// Scrubs within the current chapter (the whole item when there are none).
    private func scrubber(timeline: Timeline, time: Double) -> some View {
        let chapter = timeline.chapter(at: time)
        let range = chapter.map { $0.start...max($0.end, $0.start + 1) } ?? 0...max(timeline.duration, 1)
        return VStack(spacing: 6) {
            Slider(
                value: Binding(get: { min(max(time, range.lowerBound), range.upperBound) }, set: { scrubTime = $0 }),
                in: range,
                onEditingChanged: { editing in
                    guard !editing, let target = scrubTime else { return }
                    Task {
                        await player.seek(to: target)
                        scrubTime = nil
                    }
                }
            )
            .tint(Theme.accent)
            .accessibilityLabel(chapter == nil ? "Position" : "Position in chapter")
            .accessibilityAdjustableAction { direction in
                // VoiceOver's swipe up/down: skip like the buttons do, instead of scrubbing.
                Task { await player.skip(by: direction == .increment ? player.skipForwardSeconds : -player.skipBackSeconds) }
            }
            .accessibilityValue("\(Format.clock(time - range.lowerBound)) of \(Format.clock(range.upperBound - range.lowerBound))")
            HStack {
                Text(Format.clock(time - range.lowerBound))
                Spacer()
                Text("\(Format.percent(timeline.duration > 0 ? time / timeline.duration : 0)) · \(Format.duration(max(timeline.duration - time, 0))) left")
                Spacer()
                Text("−" + Format.clock(range.upperBound - time))
            }
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(Theme.secondary)
            .accessibilityHidden(true)
        }
    }

    private func transport(timeline: Timeline) -> some View {
        HStack {
            transportButton("backward.end.fill", "Previous chapter", size: 22, disabled: timeline.chapters.isEmpty) {
                await player.previousChapter()
            }
            Spacer()
            transportButton("gobackward.\(Int(player.skipBackSeconds))", "Back \(Int(player.skipBackSeconds)) seconds", size: 30) {
                await player.skip(by: -player.skipBackSeconds)
            }
            Spacer()
            Button(action: player.togglePlayPause) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Theme.background)
                    .frame(width: 76, height: 76)
                    .background(Theme.text, in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Spacer()
            transportButton("goforward.\(Int(player.skipForwardSeconds))", "Forward \(Int(player.skipForwardSeconds)) seconds", size: 30) {
                await player.skip(by: player.skipForwardSeconds)
            }
            Spacer()
            transportButton("forward.end.fill", "Next chapter", size: 22, disabled: timeline.nextChapterStart(after: player.currentTime) == nil) {
                await player.nextChapter()
            }
        }
    }

    private func transportButton(_ symbol: String, _ label: String, size: CGFloat, disabled: Bool = false, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .frame(width: 52, height: 52)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(label)
    }

    private func controls(timeline: Timeline) -> some View {
        HStack(spacing: 8) {
            Button(action: player.cycleRate) {
                controlLabel(title: Format.rate(player.rate), caption: "Speed")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Playback speed \(Format.rate(player.rate))")

            Menu {
                Button("Off") { player.setSleepTimer(.off) }
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Button("\(minutes) minutes") { player.setSleepTimer(.until(Date().addingTimeInterval(Double(minutes) * 60))) }
                }
                if !timeline.chapters.isEmpty {
                    Button("End of chapter") { player.setSleepTimer(.endOfChapter) }
                }
            } label: {
                controlLabel(symbol: "moon.zzz", caption: sleepCaption, highlighted: player.sleepTimer != .off)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel("Sleep timer, \(sleepCaption)")

            if !timeline.chapters.isEmpty {
                Button { showsChapters = true } label: {
                    controlLabel(symbol: "list.bullet", caption: "Chapters")
                }
                .buttonStyle(.plain)
            }

            if let loaded = player.loaded, !loaded.isEpisode {
                Button { showsBookmarks = true } label: {
                    controlLabel(symbol: "bookmark", caption: "Bookmarks")
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showsBookmarks) {
                    BookmarksSheet(client: client, itemID: loaded.key.itemID, timeline: timeline)
                        .environment(player)
                }
            }
        }
    }

    private var sleepCaption: String {
        switch player.sleepTimer {
        case .off: "Sleep"
        case .endOfChapter: "End of chapter"
        case .until(let date): "\(max(Int(date.timeIntervalSinceNow / 60) + 1, 1)) min"
        }
    }

    private func controlLabel(title: String? = nil, symbol: String? = nil, caption: String, highlighted: Bool = false) -> some View {
        VStack(spacing: 4) {
            if let title {
                Text(title).font(.callout.weight(.bold).monospacedDigit())
            }
            if let symbol {
                Image(systemName: symbol).font(.system(size: 17)).frame(height: 20)
            }
            Text(caption).font(.caption2).lineLimit(1)
        }
        .foregroundStyle(highlighted ? Theme.accent : Theme.text)
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(Theme.raised, in: .rect(cornerRadius: 12))
    }
}

private struct ChapterList: View {
    let timeline: Timeline
    let current: Chapter?
    let select: (Chapter) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Chapters").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
                    .font(.callout.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .padding(.horizontal, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(timeline.chapters) { chapter in
                            let isCurrent = chapter.id == current?.id
                            Button {
                                select(chapter)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(chapter.title)
                                        .font(.subheadline.weight(isCurrent ? .bold : .medium))
                                        .foregroundStyle(isCurrent ? Theme.accent : Theme.text)
                                    Spacer()
                                    Text(Format.duration(chapter.end - chapter.start))
                                        .font(.footnote.monospacedDigit())
                                        .foregroundStyle(Theme.secondary)
                                }
                                .padding(.horizontal, 8)
                                .frame(minHeight: 48)
                                .background(isCurrent ? Theme.raised : .clear, in: .rect(cornerRadius: 10))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(chapter.id)
                            .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        }
                    }
                }
                .onAppear { proxy.scrollTo(current?.id, anchor: .center) }
            }
        }
        .padding(12)
        .background(Theme.surface)
        .foregroundStyle(Theme.text)
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}

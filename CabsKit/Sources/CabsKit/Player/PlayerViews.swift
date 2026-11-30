import SwiftUI

/// The bar above the tab bar: what is loaded, with play/pause and +30 s, or else the Queue's
/// first entry, ready to play. With an empty Queue there is no bar.
struct MiniPlayer: View {
    let client: APIClient
    let open: () -> Void
    /// Inside the tab bar's own accessory (iOS 26.1 and later), which brings its background and
    /// keeps lists clear of it; otherwise a bar of its own above the tab bar.
    var isAccessory = false

    @Environment(Player.self) private var player

    private var coverSide: CGFloat { isAccessory ? 30 : 44 }

    var body: some View {
        if let loaded = player.loaded {
            let item = loaded.item
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    Button(action: open) {
                        HStack(spacing: 12) {
                            CoverView(item: item, client: client, pixelWidth: 200, cornerRadius: 6, episodeID: loaded.key.episodeID)
                                .frame(width: coverSide, height: coverSide)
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
                            .overlay { if player.isBuffering { BufferingRing(lineWidth: 2.5).padding(3) } }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    .accessibilityValue(player.isBuffering ? "Loading" : "")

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
                if !isAccessory {
                    ProgressBar(fraction: player.duration > 0 ? player.currentTime / player.duration : 0, height: 2)
                }
            }
            .modifier(MiniPlayerChrome(isAccessory: isAccessory, bottom: 10))
        } else if let first = player.queue.entries.first {
            HStack(spacing: 12) {
                Button {
                    // Opening the player needs it loaded; it stays paused.
                    Task {
                        await player.play(first.item, episode: first.episode, paused: true)
                        open()
                    }
                } label: {
                    HStack(spacing: 12) {
                        CoverView(item: first.item, client: client, pixelWidth: 200, cornerRadius: 6, episodeID: first.episode?.id, episode: first.episode)
                            .frame(width: coverSide, height: coverSide)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(first.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            if let subtitle = first.subtitle {
                                Text(subtitle)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open player, \(first.title)")

                Button {
                    Task { await player.play(first.item, episode: first.episode) }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 22))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play")
            }
            .modifier(MiniPlayerChrome(isAccessory: isAccessory, bottom: 8))
        }
    }

    private func subtitle(_ loaded: Player.Loaded) -> String {
        let left = Format.duration(max(player.duration - player.currentTime, 0)) + " left"
        if loaded.isEpisode { return "\(loaded.item.title) · \(left)" }
        if let chapter = player.currentChapter { return "\(chapter.title) · \(left)" }
        return left
    }
}

/// The mini player's own bar where the tab bar has no accessory; inside the accessory, only
/// some room at the sides.
private struct MiniPlayerChrome: ViewModifier {
    let isAccessory: Bool
    let bottom: CGFloat

    func body(content: Content) -> some View {
        if isAccessory {
            content.padding(.horizontal, 12)
        } else {
            content
                .padding(.horizontal, 8)
                .padding(.top, 8)
                .padding(.bottom, bottom)
                .background(Theme.raised, in: .rect(cornerRadius: 14))
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
        }
    }
}

extension View {
    /// The mini player as the tab bar's accessory, the system's place for it since iOS 26.1:
    /// it sits above the tab bar and lists end above it. Apply to the `TabView`.
    @ViewBuilder
    func miniPlayerAccessory(client: APIClient, player: Player, open: @escaping () -> Void) -> some View {
        #if os(iOS)
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: player.loaded != nil || !player.queue.entries.isEmpty) {
                MiniPlayer(client: client, open: open, isAccessory: true).environment(player)
            }
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Before iOS 26.1: the mini player as a bar above the tab bar, on each tab.
    @ViewBuilder
    func miniPlayerInset(client: APIClient, open: @escaping () -> Void) -> some View {
        if #available(iOS 26.1, macOS 99, *) {
            self
        } else {
            safeAreaInset(edge: .bottom, spacing: 0) {
                MiniPlayer(client: client, open: open)
            }
        }
    }
}

/// The full player, after Castro's: two pages chosen at the top (the cover, or sleep timer and
/// speed), then the chapter with its neighbours, title, transport, scrubber and a row for
/// AirPlay, chapters and bookmarks.
struct PlayerView: View {
    let client: APIClient

    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var scrub = Scrubbing()
    @State private var showsChapters = false
    @State private var showsBookmarks = false
    @State private var page = Page.cover
    /// Counts the times the player started to close, by its button or by a swipe down.
    @State private var closeStarts = 0

    enum Page { case cover, settings }

    /// The sleep timer's choices: minutes, or the end of the chapter.
    enum Sleep: Hashable { case off, minutes(Int), chapter }

    /// Castro's steps.
    static let sleepMinutes = [5, 10, 15, 20, 30, 40, 50, 60]

    var body: some View {
        Group {
            if let loaded = player.loaded, let timeline = player.timeline {
                content(loaded: loaded, timeline: timeline)
            }
        }
        #if os(iOS)
        // Behind everything and out of the way of touches, which it would otherwise take.
        .background { LeavingReporter { closeStarts += 1 }.allowsHitTesting(false).accessibilityHidden(true) }
        #endif
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .preferredColorScheme(.dark)
        // A tap from the phone when the player starts to close; RootView gives the one for
        // its arrival.
        .sensoryFeedback(.impact(weight: .heavy), trigger: closeStarts)
    }

    private func content(loaded: Player.Loaded, timeline: Timeline) -> some View {
        let time = scrub.time ?? player.currentTime
        let item = loaded.item
        return VStack(spacing: 0) {
            ZStack {
                Picker("Page", selection: Binding(get: { page }, set: { new in withAnimation { page = new } })) {
                    Image(systemName: "square").accessibilityLabel("Cover").tag(Page.cover)
                    Image(systemName: "gearshape.fill").accessibilityLabel("Sleep timer and speed").tag(Page.settings)
                }
                .pickerStyle(.segmented)
                .frame(width: 130)
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 20, weight: .semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close player")
                    Spacer()
                }
            }
            .padding(.top, 12)
            .padding(.horizontal, 24)

            pages(loaded: loaded, timeline: timeline, time: time)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 16)

            controls(loaded: loaded, timeline: timeline, time: time)
                .padding(.horizontal, 24)
        }
        .padding(.bottom, 12)
        .sheet(isPresented: $showsChapters) {
            ChapterList(timeline: timeline, current: timeline.chapter(at: player.currentTime), time: player.currentTime, art: { player.chapterArt(at: $0.start) }) { chapter in
                Task { await player.seek(to: chapter.start) }
            }
        }
    }

    /// The two pages, swiped between sideways or chosen at the top.
    @ViewBuilder
    private func pages(loaded: Player.Loaded, timeline: Timeline, time: Double) -> some View {
        // The chapter's own picture, when its file has one, takes the cover's place.
        let cover = Group {
            if let picture = player.chapterArt(at: time)?.picture {
                Image(platformImage: picture)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 16))
                    .accessibilityHidden(true)
            } else {
                CoverView(item: loaded.item, client: client, pixelWidth: 900, cornerRadius: 16, episodeID: loaded.key.episodeID)
            }
        }
        .frame(maxWidth: 320, maxHeight: 320)
        .padding(.horizontal, 24)
        let settings = settings(timeline: timeline)
            .padding(.horizontal, 24)
        #if os(iOS)
        TabView(selection: $page) {
            cover.tag(Page.cover)
            settings.tag(Page.settings)
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        #else
        switch page {
        case .cover: cover
        case .settings: settings
        }
        #endif
    }

    /// What stays under both pages: chapter, title, transport, scrubber and the row of extras.
    private func controls(loaded: Player.Loaded, timeline: Timeline, time: Double) -> some View {
        let item = loaded.item
        return VStack(spacing: 0) {
            if let chapter = timeline.chapter(at: time) {
                chapterBar(chapter, timeline: timeline)
            }
            VStack(spacing: 4) {
                Text(loaded.title)
                    .font(.title3.weight(.bold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if let line = loaded.isEpisode ? item.title : loaded.author {
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.top, 6)

            transport
                .padding(.top, 18)

            scrubber(timeline: timeline, time: time)
                .padding(.top, 18)

            extras(loaded: loaded, timeline: timeline, time: time)
                .padding(.top, 14)
        }
    }

    /// The chapter being heard between the buttons to the one before and the one after; tapping
    /// its name lists them all.
    private func chapterBar(_ chapter: Chapter, timeline: Timeline) -> some View {
        HStack(spacing: 8) {
            Button { Task { await player.previousChapter() } } label: {
                Image(systemName: "chevron.left.2").frame(width: 44, height: 36)
            }
            .accessibilityLabel("Previous chapter")
            Button { showsChapters = true } label: {
                Text(chapter.title.uppercased())
                    .font(.caption.weight(.semibold))
                    .tracking(0.6)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
            .accessibilityLabel("Chapters, \(chapter.title)")
            Button { Task { await player.nextChapter() } } label: {
                Image(systemName: "chevron.right.2").frame(width: 44, height: 36)
            }
            .disabled(timeline.nextChapterStart(after: player.currentTime) == nil)
            .accessibilityLabel("Next chapter")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.secondary)
    }

    /// The second page: sleep timer and speed.
    private func settings(timeline: Timeline) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Label { sleepCaption } icon: { Image(systemName: "moon.zzz.fill") }
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                Picker("Sleep timer", selection: Binding(get: { sleepChoice }, set: { setSleep($0) })) {
                    Text("Off").tag(Sleep.off)
                    ForEach(Self.sleepMinutes, id: \.self) { Text("\($0)").tag(Sleep.minutes($0)) }
                    if !timeline.chapters.isEmpty {
                        Image(systemName: "book.closed").accessibilityLabel("End of chapter").tag(Sleep.chapter)
                    }
                }
                .pickerStyle(.segmented)
            }
            VStack(alignment: .leading, spacing: 8) {
                Label("Speed \(Format.rate(player.rate))", systemImage: "speedometer")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                // Castro's steps, a tenth apart: too many for a row of buttons.
                Slider(
                    value: Binding(get: { Double(player.rate) }, set: { player.chooseRate(Float($0)) }),
                    in: Double(Player.speeds.first ?? 1)...Double(Player.speeds.last ?? 1),
                    step: 0.1
                ) {
                    Text("Playback speed")
                } minimumValueLabel: {
                    Text(Format.rate(Player.speeds.first ?? 1)).font(.caption).foregroundStyle(Theme.secondary)
                } maximumValueLabel: {
                    Text(Format.rate(Player.speeds.last ?? 1)).font(.caption).foregroundStyle(Theme.secondary)
                }
                .tint(Theme.accent)
            }
        }
    }

    private var sleepChoice: Sleep {
        switch player.sleepTimer {
        case .off: .off
        case .endOfChapter: .chapter
        case .until(_, let minutes): .minutes(minutes)
        }
    }

    private func setSleep(_ choice: Sleep) {
        switch choice {
        case .off: player.setSleepTimer(.off)
        case .minutes(let minutes): player.setSleepTimer(.until(Date().addingTimeInterval(Double(minutes) * 60), minutes: minutes))
        case .chapter: player.setSleepTimer(.endOfChapter)
        }
    }

    /// Scrubs over the whole book or episode, as in Castro: time heard on the left, time left
    /// on the right.
    private func scrubber(timeline: Timeline, time: Double) -> some View {
        let length = max(timeline.duration, 1)
        return VStack(spacing: 6) {
            Slider(
                value: Binding(get: { min(max(time, 0), length) }, set: { seek(to: scrub.changed(to: $0)) }),
                in: 0...length,
                onEditingChanged: { seek(to: scrub.editing($0)) }
            )
            .tint(Theme.accent)
            .accessibilityLabel("Position")
            .accessibilityAdjustableAction { direction in
                // VoiceOver's swipe up/down: skip like the buttons do, instead of scrubbing.
                Task { await player.skip(by: direction == .increment ? player.skipForwardSeconds : -player.skipBackSeconds) }
            }
            .accessibilityValue("\(Format.clock(time)) of \(Format.clock(timeline.duration))")
            HStack {
                Text(Format.clock(time))
                Spacer()
                Text("−" + Format.clock(max(timeline.duration - time, 0)))
            }
            .font(.caption.weight(.medium).monospacedDigit())
            .foregroundStyle(Theme.secondary)
            .accessibilityHidden(true)
        }
    }

    /// Sends the player where the scrubber says, if it says anywhere.
    private func seek(to target: Double?) {
        guard let target else { return }
        Task {
            await player.seek(to: target)
            scrub.arrived(at: target)
        }
    }

    private var transport: some View {
        HStack {
            Spacer()
            transportButton("gobackward.\(Int(player.skipBackSeconds))", "Back \(Int(player.skipBackSeconds)) seconds", size: 38) {
                await player.skip(by: -player.skipBackSeconds)
            }
            Spacer()
            Button(action: player.togglePlayPause) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 52))
                    .frame(width: 84, height: 84)
                    .overlay { if player.isBuffering { BufferingRing(lineWidth: 3.5) } }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            .accessibilityValue(player.isBuffering ? "Loading" : "")
            Spacer()
            transportButton("goforward.\(Int(player.skipForwardSeconds))", "Forward \(Int(player.skipForwardSeconds)) seconds", size: 38) {
                await player.skip(by: player.skipForwardSeconds)
            }
            Spacer()
        }
    }

    private func transportButton(_ symbol: String, _ label: String, size: CGFloat, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .frame(width: 64, height: 64)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// The row under the scrubber: where the sound goes, the chapters, the chapter's link,
    /// the bookmarks.
    private func extras(loaded: Player.Loaded, timeline: Timeline, time: Double) -> some View {
        HStack(spacing: 36) {
            #if os(iOS)
            RoutePicker()
                .frame(width: 44, height: 44)
                .accessibilityLabel("AirPlay")
            #endif
            if !timeline.chapters.isEmpty {
                Button { showsChapters = true } label: {
                    Image(systemName: "list.bullet").font(.system(size: 22)).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Chapters")
            }
            if let link = player.chapterArt(at: time)?.link {
                Link(destination: link) {
                    Image(systemName: "link").font(.system(size: 22)).frame(width: 44, height: 44)
                }
                .foregroundStyle(Theme.text)
                .accessibilityLabel("Open chapter link")
            }
            if !loaded.isEpisode {
                Button { showsBookmarks = true } label: {
                    Image(systemName: "bookmark").font(.system(size: 22)).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Bookmarks")
                .sheet(isPresented: $showsBookmarks) {
                    BookmarksSheet(client: client, itemID: loaded.key.itemID, timeline: timeline)
                        .environment(player)
                }
            }
        }
        .buttonStyle(.plain)
    }

    /// The timer's state; with minutes chosen, the time left, counting down as in Castro.
    private var sleepCaption: Text {
        switch player.sleepTimer {
        case .off: Text("Sleep timer")
        case .endOfChapter: Text("Sleeps at the end of the chapter")
        case .until(let date, _): Text("Sleeps in ") + Text(timerInterval: Date.now...max(date, .now), countsDown: true)
        }
    }
}

#if os(iOS)
import AVKit

/// Says when the screen it is on starts to go away. For a sheet that is the moment its
/// button closes it or a swipe down takes hold of it; SwiftUI itself only reports the end
/// (`onDisappear`, the sheet's `onDismiss`).
private struct LeavingReporter: UIViewControllerRepresentable {
    let action: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.action = action
    }

    final class Controller: UIViewController {
        var action: () -> Void = {}

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            action()
        }
    }
}

/// The system's AirPlay button.
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = UIColor(Theme.text)
        view.activeTintColor = UIColor(Theme.accent)
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif

/// The chapters, after Castro's: those already heard are ticked, and the one being heard stands
/// out with the time left in it. Tapping one jumps to it.
private struct ChapterList: View {
    let timeline: Timeline
    let current: Chapter?
    let time: Double
    /// A chapter's picture and link, if its file has any.
    let art: (Chapter) -> Player.ChapterArt?
    let select: (Chapter) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(timeline.chapters) { chapter in
                            let isCurrent = chapter.id == current?.id
                            let art = art(chapter)
                            HStack(spacing: 0) {
                                Button {
                                    select(chapter)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: chapter.end <= time ? "checkmark.circle.fill" : (isCurrent ? "waveform.circle.fill" : "circle"))
                                            .font(.system(size: 20))
                                            .foregroundStyle(isCurrent ? Theme.background : Theme.secondary)
                                            .accessibilityLabel(chapter.end <= time ? "Heard" : "")
                                        if let picture = art?.picture {
                                            Image(platformImage: picture)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 40, height: 40)
                                                .clipShape(.rect(cornerRadius: 6))
                                                .accessibilityHidden(true)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(chapter.title)
                                                .font(.subheadline.weight(.semibold))
                                                .multilineTextAlignment(.leading)
                                            Text(isCurrent ? Format.duration(max(chapter.end - time, 0)) + " remaining" : Format.duration(chapter.end - chapter.start))
                                                .font(.footnote)
                                                .opacity(0.7)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.leading, 14)
                                    .frame(minHeight: 56)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if let link = art?.link {
                                    Link(destination: link) {
                                        Image(systemName: "link")
                                            .font(.system(size: 16, weight: .semibold))
                                            .frame(width: 48, height: 56)
                                    }
                                    .accessibilityLabel("Open the link of \(chapter.title)")
                                } else {
                                    Spacer().frame(width: 14)
                                }
                            }
                            .foregroundStyle(isCurrent ? Theme.background : Theme.text)
                            .background(isCurrent ? Theme.text : Theme.raised, in: .rect(cornerRadius: 12))
                            .id(chapter.id)
                            .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        }
                    }
                    .padding(16)
                }
                .onAppear { proxy.scrollTo(current?.id, anchor: .center) }
            }
            .background(Theme.surface)
            .inlineNavigationTitle("Chapters")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}

/// A turning ring around play/pause while the audio is still on its way, as in Castro.
///
/// AVPlayer waits a moment at every start and seek, even in a download (about 0.15 s on a
/// Mac), so the ring shows only once a wait has lasted half a second.
private struct BufferingRing: View {
    let lineWidth: CGFloat
    @State private var isShown = false
    @State private var isTurning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.3)
            .stroke(Theme.accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(isTurning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: isTurning)
            .opacity(isShown ? 1 : 0)
            .task {
                guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return } // gone sooner
                isShown = true
                isTurning = true
            }
            .accessibilityHidden(true)
    }
}

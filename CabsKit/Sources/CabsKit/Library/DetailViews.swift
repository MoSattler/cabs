import SwiftUI

/// Book detail: cover, who wrote and reads it, where you are, description and chapters.
/// Play and queue actions arrive with the player (M2) and the queue (M3).
struct BookDetailView: View {
    let client: APIClient
    let item: LibraryItem

    @Environment(Player.self) private var player
    @State private var detail: LibraryItem?
    @State private var progress: MediaProgress?
    @State private var errorMessage: String?

    private var book: LibraryItem { detail ?? item }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .bottom, spacing: 16) {
                    CoverView(item: book, client: client, pixelWidth: 600, cornerRadius: 12)
                        .frame(width: 148)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(book.title)
                            .font(.title2.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        if let author = book.author {
                            Text(author).font(.subheadline.weight(.medium)).foregroundStyle(Theme.accent)
                        }
                        if let narrator = book.narrator {
                            Text("Read by \(narrator)").font(.footnote).foregroundStyle(Theme.secondary)
                        }
                        if let series = book.series {
                            Text(series).font(.footnote).foregroundStyle(Theme.secondary)
                        }
                        Text(summary).font(.footnote).foregroundStyle(Theme.secondary)
                    }
                }

                if let position {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressBar(fraction: position.finished ? 1 : position.time / max(book.media.duration ?? 1, 1), height: 4)
                        Text(progressText(position))
                            .font(.footnote)
                            .foregroundStyle(Theme.secondary)
                    }
                }

                HStack(spacing: 8) {
                    playButton
                    Menu {
                        QueueActions(item: item)
                    } label: {
                        Image(systemName: "text.line.last.and.arrowtriangle.forward")
                            .font(.system(size: 18, weight: .semibold))
                            .frame(width: 54, height: 54)
                            .background(Theme.raised, in: .rect(cornerRadius: 14))
                    }
                    .menuIndicator(.hidden)
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.queue.contains(item) ? "Queued. Queue options" : "Add to Queue")
                    DownloadStatus(item: item)
                }

                DescriptionText(plain: book.media.metadata.descriptionPlain, html: book.media.metadata.description)
                    .font(.subheadline)
                    .lineSpacing(3)
                    .foregroundStyle(Theme.text.opacity(0.85))

                if let message = errorMessage {
                    LoadFailedView(message: message) { await load() }
                }

                if let chapters = detail?.media.chapters, !chapters.isEmpty {
                    chapterList(chapters)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(Theme.background)
        .inlineNavigationTitle(book.title)
        .task { await load() }
    }

    private var playButton: some View {
        let isCurrent = player.isCurrent(item)
        let started = progress.map { !$0.isFinished && $0.currentTime > 0 } ?? false
        let title = isCurrent && player.isPlaying ? "Pause" : (isCurrent || started ? "Resume" : "Play")
        return Button {
            if isCurrent {
                player.togglePlayPause()
            } else {
                Task { await player.play(item) }
            }
        } label: {
            HStack(spacing: 8) {
                if player.isLoading && !isCurrent {
                    ProgressView().tint(Theme.onAccent)
                } else {
                    Image(systemName: isCurrent && player.isPlaying ? "pause.fill" : "play.fill")
                }
                Text(title)
            }
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(player.isLoading)
    }

    private var summary: String {
        var parts: [String] = []
        if let duration = book.media.duration { parts.append(Format.duration(duration)) }
        if let count = detail?.media.chapters?.count ?? book.media.numChapters, count > 0 {
            parts.append(count == 1 ? "1 chapter" : "\(count) chapters")
        }
        return parts.joined(separator: " · ")
    }

    /// Where the listener is: live from the player while this book is loaded, else as last saved.
    private var position: (time: Double, finished: Bool)? {
        if player.isCurrent(item) { return (player.currentTime, false) }
        return progress.map { ($0.currentTime, $0.isFinished) }
    }

    private func progressText(_ position: (time: Double, finished: Bool)) -> String {
        if position.finished { return "Finished" }
        let duration = book.media.duration ?? 0
        var parts = [Format.percent(duration > 0 ? position.time / duration : 0), Format.duration(max(duration - position.time, 0)) + " left"]
        if let chapter = currentChapter(at: position.time) { parts.append(chapter.title) }
        return parts.joined(separator: " · ")
    }

    private func currentChapter(at time: Double) -> Chapter? {
        detail?.media.chapters?.first { $0.start <= time && time < $0.end }
    }

    private func chapterList(_ chapters: [Chapter]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Chapters").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(chapters.count)").font(.footnote).foregroundStyle(Theme.secondary)
            }
            ForEach(chapters) { chapter in
                let state = chapterState(chapter)
                HStack(spacing: 12) {
                    Group {
                        switch state {
                        case .done: Image(systemName: "checkmark")
                        case .current: Image(systemName: "play.fill")
                        case .upcoming: Color.clear
                        }
                    }
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(state == .current ? Theme.accent : Theme.tertiary)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                    Text(chapter.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(state == .done ? Theme.secondary : state == .current ? Theme.accent : Theme.text)
                    Spacer()
                    Text(Format.duration(chapter.end - chapter.start))
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Theme.secondary)
                }
                .frame(minHeight: 48)
                .padding(.horizontal, 8)
                .background(state == .current ? Theme.surface : .clear, in: .rect(cornerRadius: 10))
                .accessibilityElement(children: .combine)
                .accessibilityValue(state.accessibilityValue)
            }
        }
    }

    private enum ChapterState {
        case done, current, upcoming

        var accessibilityValue: String {
            switch self {
            case .done: "Played"
            case .current: "Now"
            case .upcoming: ""
            }
        }
    }

    private func chapterState(_ chapter: Chapter) -> ChapterState {
        guard let position else { return .upcoming }
        if position.finished || chapter.end <= position.time { return .done }
        return chapter.start <= position.time ? .current : .upcoming
    }

    private func load() async {
        do {
            async let detail = client.item(item.id)
            async let progress = client.mediaProgress()
            let (loaded, allProgress) = try await (detail, progress)
            self.detail = loaded
            self.progress = allProgress[ProgressKey(itemID: item.id)]
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// A podcast's screen, after Castro's: the show, a button to its settings, and its episodes
/// as the Inbox shows them, newest or oldest first or only those queued or played. Tapping an
/// episode opens its actions; its chevron opens the episode.
struct PodcastDetailView: View {
    let client: APIClient
    let item: LibraryItem

    enum Filter: String, CaseIterable {
        case newest = "Newest", oldest = "Oldest", queued = "Queued", played = "Played"
    }

    @Environment(Player.self) private var player
    @Environment(InboxStore.self) private var inbox
    @Environment(PodcastFeeds.self) private var feeds
    @Environment(EpisodeFetcher.self) private var fetcher
    @Environment(\.dismiss) private var dismiss
    @State private var detail: LibraryItem?
    @State private var progress: [ProgressKey: MediaProgress] = [:]
    @State private var errorMessage: String?
    /// The feed episode whose buttons are open (one the server doesn't have yet).
    @State private var expandedInFeed: String?
    @State private var filter = Filter.newest
    @State private var query = ""
    @State private var expanded: ProgressKey?
    @State private var showsSettings = false
    /// Nil until the server has said: the settings offer only what it would allow.
    @State private var abilities: APIClient.Abilities?
    @State private var showsWholeDescription = false

    private var podcast: LibraryItem { detail ?? item }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// One line of the episode list: an episode the server has, or one that so far is only
    /// in the feed.
    enum Row: Identifiable {
        case held(MediaEntry)
        case inFeed(FeedEpisode)

        var id: String {
            switch self {
            case .held(let entry): "held/\(entry.id.episodeID ?? entry.id.itemID)"
            case .inFeed(let episode): "feed/\(episode.key)"
            }
        }

        var title: String {
            switch self {
            case .held(let entry): entry.title
            case .inFeed(let episode): episode.title
            }
        }

        /// Seconds since 1970.
        var published: Double {
            switch self {
            case .held(let entry): (entry.episode?.publishedAt ?? 0) / 1000
            case .inFeed(let episode): episode.published?.timeIntervalSince1970 ?? 0
            }
        }
    }

    /// The episodes the filter picks, or, while searching, those whose title has what was
    /// typed (nothing until something is). The whole feed, as in Castro: what the server
    /// doesn't have yet is listed too, and fetched when it is asked for.
    private func rows(searching: Bool) -> [Row] {
        let held = detail?.media.episodes ?? []
        let entries = held.map { Row.held(MediaEntry(item: podcast, episode: $0)) }
        let all = (entries + FeedEpisode.missing(feeds.episodes[item.id] ?? [], from: held).map(Row.inFeed))
            .sorted { $0.published > $1.published }
        if searching {
            let query = trimmedQuery
            return query.isEmpty ? [] : all.filter { $0.title.localizedStandardContains(query) }
        }
        return all
            .filter { row in
                switch (filter, row) {
                case (.newest, _), (.oldest, _): true
                case (.queued, .held(let entry)): player.queue.contains(entry.id)
                case (.played, .held(let entry)): progress[entry.id]?.isFinished == true
                case (.queued, .inFeed), (.played, .inFeed): false
                }
            }
            .reversed(filter == .oldest)
    }

    var body: some View {
        SearchAware { isSearching in
            // As in Castro, a search has the screen to itself: the podcast and the filter
            // make way for the results.
            let searching = isSearching || !trimmedQuery.isEmpty
            episodeList(rows(searching: searching), searching: searching)
        }
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search episodes")
        #else
        .searchable(text: $query, prompt: "Search episodes")
        #endif
        .inlineNavigationTitle(podcast.title)
        .sheet(isPresented: $showsSettings) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 16) {
                        // How Cabs treats the podcast, then what the server does for it.
                        ShowSettingsCard(podcastID: item.id)
                        if let abilities, abilities.canUpdate || abilities.isAdmin {
                            PodcastServerCard(client: client, podcast: podcast, abilities: abilities, reload: { await load() }) { _ in
                                fetcher.follow(item)
                            }
                        }
                        if abilities?.canDelete == true {
                            UnsubscribeCard(podcast: podcast) {
                                showsSettings = false
                                dismiss()
                            }
                        }
                    }
                    .padding(20)
                }
                .background(Theme.background)
                .inlineNavigationTitle(podcast.title)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { showsSettings = false } }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .task {
            // The server may be fetching episodes (just subscribed, or its schedule found
            // some). The session follows that, so it goes on when this page is left.
            fetcher.follow(item)
            await load()
            // The rest of the feed comes in behind what the server has.
            await feeds.load(for: podcast)
        }
        .task { abilities = (try? await client.abilities()) ?? abilities }
        .refreshable {
            await Self.lookForNew(in: podcast, feeds: feeds, fetcher: fetcher)
            await load()
        }
        // Episodes have arrived on the server.
        .onChange(of: fetcher.arrivals) { Task { await load() } }
    }

    private func episodeList(_ rows: [Row], searching: Bool) -> some View {
        List {
            Group {
                if !searching {
                    header
                    Picker("Episodes", selection: $filter) {
                        ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                }
                if let message = errorMessage {
                    LoadFailedView(message: message) { await load() }
                }
                // An episode being fetched says so on its own line of the list. This is for
                // those that have none: the feed isn't read yet, or doesn't list them.
                let unlisted = (fetcher.incoming[item.id] ?? []).subtracting(rows.compactMap { if case .inFeed(let episode) = $0 { episode.key } else { nil } }).count
                if unlisted > 0, !searching {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(unlisted == 1 ? "Your server is fetching an episode…" : "Your server is fetching \(unlisted) episodes…")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                if detail != nil, rows.isEmpty, !trimmedQuery.isEmpty {
                    ContentUnavailableView.search(text: trimmedQuery)
                }
            }
            .listRowBackground(Theme.background)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))

            ForEach(rows) { row in
                Group {
                    switch row {
                    case .held(let entry):
                        EntryRow(
                            entry: entry, client: client, download: player.downloads.state(of: entry.id), mark: mark(for: entry),
                            isExpanded: expanded == entry.id,
                            actions: expanded == entry.id ? actions(for: entry) : [],
                            toggle: {
                                expanded = expanded == entry.id ? nil : entry.id
                                expandedInFeed = nil
                            }
                        )
                        .contextMenu {
                            QueueActions(item: item, episode: entry.episode)
                        }
                    case .inFeed(let episode):
                        FeedEpisodeRow(
                            episode: episode, podcast: podcast, client: client,
                            state: state(of: episode),
                            isExpanded: expandedInFeed == episode.key,
                            actions: expandedInFeed == episode.key ? actions(for: episode) : [],
                            toggle: {
                                expandedInFeed = expandedInFeed == episode.key ? nil : episode.key
                                expanded = nil
                            }
                        )
                    }
                }
                .listRowInsets(EdgeInsets(top: 2, leading: 14, bottom: 2, trailing: 14))
                .listRowBackground(Theme.background)
                .listRowSeparator(.hidden)
            }

            if feeds.loading.contains(item.id), !searching {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading the rest of the feed…").font(.subheadline).foregroundStyle(Theme.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(Theme.background)
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                CoverView(item: podcast, client: client, pixelWidth: 400, cornerRadius: 12)
                    .frame(width: 110)
                VStack(alignment: .leading, spacing: 4) {
                    Text(podcast.title)
                        .font(.title2.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    if let author = podcast.author {
                        Text(author).font(.subheadline.weight(.semibold))
                    }
                    if let count = detail?.media.episodes?.count ?? podcast.media.numEpisodes {
                        // With the feed read: everything in it, and how much of it is here.
                        let inFeed = FeedEpisode.missing(feeds.episodes[item.id] ?? [], from: detail?.media.episodes ?? []).count
                        Text(inFeed > 0
                            ? "\(count + inFeed) episodes · \(count) on your server"
                            : count == 1 ? "1 episode" : "\(count) episodes")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondary)
                    }
                }
            }
            Button { showsWholeDescription.toggle() } label: {
                DescriptionText(plain: podcast.media.metadata.descriptionPlain, html: podcast.media.metadata.description)
                    .font(.subheadline)
                    .lineLimit(showsWholeDescription ? nil : 3)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(Theme.text.opacity(0.85))
            }
            .buttonStyle(.plain)
            .accessibilityHint(showsWholeDescription ? "Shows less" : "Shows all of it")
            Button("Show Settings") { showsSettings = true }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(Theme.text)
                .foregroundStyle(Theme.background)
                .fontWeight(.semibold)
        }
    }

    private func mark(for entry: MediaEntry) -> EntryCover.Mark? {
        if player.currentKey == entry.id { return player.isPlaying ? .playing : .paused }
        // What is in the Queue is to be heard, also when it was heard before.
        if player.queue.contains(entry.id) { return .queued }
        if inbox.entries.contains(where: { $0.id == entry.id }) { return .inbox }
        return progress[entry.id]?.isFinished == true ? .played : nil
    }

    private func state(of episode: FeedEpisode) -> EpisodeFetcher.State? {
        fetcher.state(of: episode, in: item.id)
    }

    /// An episode the server doesn't have yet: it fetches it first, then it is played or
    /// queued like any other.
    private func actions(for episode: FeedEpisode) -> [RowActionBar.Action] {
        guard state(of: episode) != .fetching else { return [] }
        func fetch(_ then: EpisodeFetcher.Then) -> () -> Void {
            { Task { await fetcher.fetch(episode, of: podcast, then: then) } }
        }
        return [
            .init("Play", "play.fill", run: fetch(.play)),
            .init("Play Next", "text.line.first.and.arrowtriangle.forward", run: fetch(.queue(.next))),
            .init("Play Last", "text.line.last.and.arrowtriangle.forward", run: fetch(.queue(.last))),
        ]
    }

    private func actions(for entry: MediaEntry) -> [RowActionBar.Action] {
        // The row of buttons stays open after a tap; it closes when the entry is tapped again.
        EntryActions(entry: entry, player: player, inbox: inbox, isPlayed: progress[entry.id]?.isFinished == true).all {
            progress[entry.id] = nil
            Task { await load() }
        }
    }

    /// Pulled down: the server looks in the feed for new episodes now, as its schedule would,
    /// and downloads them, which `fetcher` follows. Then the feed is read again, so the page
    /// lists what the server's look missed. The server lets only its admins do either.
    static func lookForNew(in podcast: LibraryItem, feeds: PodcastFeeds, fetcher: EpisodeFetcher) async {
        guard await fetcher.checkForNew(podcast) else { return }
        await feeds.load(for: podcast, fresh: true)
    }

    private func load() async {
        do {
            async let detail = client.item(item.id)
            async let progress = client.mediaProgress()
            (self.detail, self.progress) = try await (detail, progress)
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

private extension Array {
    func reversed(_ condition: Bool) -> [Element] { condition ? reversed() : self }
}

/// What can be done with an episode from its podcast's list or its own screen. In the Queue:
/// Play, Mark as Played, Remove. Not in it: Play, Play Next, Play Last, Mark as Played unless it
/// was heard to the end, and Archive if it waits in the Inbox. Marking as played tells the
/// server, so it doesn't matter whether the episode is on this device.
@MainActor
struct EntryActions {
    let entry: MediaEntry
    let player: Player
    let inbox: InboxStore
    /// Heard to the end, as the server last said: there is nothing left to mark.
    var isPlayed = false

    /// `afterChange` runs once the server has heard of a change to where the entry stands:
    /// marked as played, or queued again after having been played.
    func all(afterChange: @escaping () -> Void = {}) -> [RowActionBar.Action] {
        let isLoaded = player.currentKey == entry.id
        let pauses = isLoaded && player.isPlaying
        let play = RowActionBar.Action(pauses ? "Pause" : "Play", pauses ? "pause.fill" : "play.fill", isLoading: player.loadingKey == entry.id) {
            if isLoaded {
                player.togglePlayPause()
            } else {
                Task { await player.play(entry.item, episode: entry.episode) }
            }
        }
        let markPlayed = RowActionBar.Action("Mark as Played", "checkmark") {
            // Finished, it has nothing left to wait for in the Inbox.
            inbox.remove(entry.id)
            Task {
                await player.markPlayed(entry.id).value
                afterChange()
            }
        }
        if player.queue.contains(entry.id) {
            return [play, markPlayed, .init("Remove from Queue", "xmark") {
                player.removeFromQueue(entry.id)
            }]
        }
        // Outside the Queue it can be played, queued or ticked off, and, if it is waiting in
        // the Inbox, taken out of it unheard as the Inbox does.
        let archive = inbox.entries.first { $0.id == entry.id }.map { waiting in
            RowActionBar.Action("Archive", "xmark") { inbox.archive(waiting) }
        }
        return [
            play,
            .init("Play Next", "text.line.first.and.arrowtriangle.forward") {
                Task {
                    await player.enqueue(entry, at: .next).value
                    afterChange()
                }
            },
            .init("Play Last", "text.line.last.and.arrowtriangle.forward") {
                Task {
                    await player.enqueue(entry, at: .last).value
                    afterChange()
                }
            },
        ] + [isPlayed ? nil : markPlayed, archive].compactMap(\.self)
    }
}

/// An episode's own screen, after Castro's: cover, title, date, length and size, where it
/// stands, its show, the whole description, and its actions along the bottom.
struct EpisodeDetailView: View {
    let client: APIClient
    let podcast: LibraryItem
    let episode: Episode

    @Environment(Player.self) private var player
    @Environment(InboxStore.self) private var inbox
    @Environment(\.openInLibrary) private var openInLibrary
    @State private var progress: MediaProgress?

    private var entry: MediaEntry { MediaEntry(item: podcast, episode: episode) }

    private var podcastRow: some View {
        HStack(spacing: 14) {
            CoverView(item: podcast, client: client, pixelWidth: 200, cornerRadius: 6)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(podcast.title).font(.headline)
                if let author = podcast.author {
                    Text(author).font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 16) {
                    EntryCover(entry: entry, client: client, download: player.downloads.state(of: entry.id), side: 140)
                    VStack(alignment: .leading, spacing: 10) {
                        Text(episode.title)
                            .font(.title3.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        if let date = episode.publishedDate {
                            Text(Format.relativeDay(date))
                                .font(.subheadline)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Theme.raised, in: .capsule)
                        }
                        Text(facts)
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondary)
                    }
                }
                if !statuses.isEmpty {
                    // Sideways when they don't all fit, rather than cut short.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(statuses, id: \.text) { status in
                                Label(status.text, systemImage: status.symbol)
                                    .font(.subheadline.weight(.medium))
                                    .fixedSize()
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Theme.accent.opacity(0.15), in: .capsule)
                            }
                        }
                    }
                }
                // The podcast lives in the Library: from another tab it opens there.
                if let openInLibrary {
                    Button { openInLibrary(podcast) } label: { podcastRow }
                        .buttonStyle(.plain)
                } else {
                    NavigationLink(value: podcast) { podcastRow }
                        .buttonStyle(.plain)
                }
                DescriptionText(plain: nil, html: episode.description, links: true)
                    .font(.body)
                    .lineSpacing(4)
                    .tint(Theme.accent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(Theme.background)
        .safeAreaInset(edge: .bottom) {
            RowActionBar(actions: EntryActions(entry: entry, player: player, inbox: inbox, isPlayed: progress?.isFinished == true).all { Task { await load() } })
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .inlineNavigationTitle("")
        .task { await load() }
        .onChange(of: player.isPlaying) { Task { await load() } }
    }

    /// "18m • 36.2 MB"
    private var facts: String {
        [
            episode.length.map(Format.duration),
            episode.fileSize.map { $0.formatted(.byteCount(style: .file)) },
        ].compactMap(\.self).joined(separator: " • ")
    }

    /// Where the episode stands, as Castro's chips: how far along, in the Queue, on the device.
    private var statuses: [(text: String, symbol: String)] {
        var statuses: [(text: String, symbol: String)] = []
        if player.currentKey == entry.id {
            statuses.append((player.isPlaying ? "Playing" : "Paused", "waveform"))
        } else if progress?.isFinished == true {
            statuses.append(("Played", "checkmark.circle.fill"))
        } else if let progress, progress.currentTime > 0 {
            statuses.append((Format.duration(progress.remaining) + " left", "clock"))
        }
        if player.queue.contains(entry.id) { statuses.append(("In Queue", Theme.queueSymbol)) }
        switch player.downloads.state(of: entry.id) {
        case .done: statuses.append(("Downloaded", "arrow.down.circle"))
        case .downloading(let fraction): statuses.append(("Downloading " + Format.percent(fraction), "arrow.down.circle"))
        case .waiting(let wait): statuses.append((wait.label, wait.symbol))
        case .failed: statuses.append(("Download failed", "exclamationmark.circle"))
        case .none: break
        }
        return statuses
    }

    private func load() async {
        progress = try? await client.mediaProgress()[entry.id]
    }
}

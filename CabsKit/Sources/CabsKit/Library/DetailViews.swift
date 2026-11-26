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
                            .font(.system(size: 24, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        if let author = book.author {
                            Text(author).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.accent)
                        }
                        if let narrator = book.narrator {
                            Text("Read by \(narrator)").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        }
                        if let series = book.series {
                            Text(series).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        }
                        Text(summary).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                    }
                }

                if let position {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressBar(fraction: position.finished ? 1 : position.time / max(book.media.duration ?? 1, 1), height: 4)
                        Text(progressText(position))
                            .font(.system(size: 13))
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
                    DownloadButton(item: item)
                }

                if let description = book.media.metadata.description.map(Format.plainText), !description.isEmpty {
                    Text(description)
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .foregroundStyle(Theme.text.opacity(0.85))
                }

                if let message = errorMessage {
                    RetryMessage(message: message) { await load() }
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
                Text("Chapters").font(.system(size: 20, weight: .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(chapters.count)").font(.system(size: 13)).foregroundStyle(Theme.secondary)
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
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(state == .current ? Theme.accent : Theme.tertiary)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                    Text(chapter.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(state == .done ? Theme.secondary : state == .current ? Theme.accent : Theme.text)
                    Spacer()
                    Text(Format.duration(chapter.end - chapter.start))
                        .font(.system(size: 13).monospacedDigit())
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

/// Podcast detail: the show and its episodes, newest first, with played and in-progress states.
/// Per-show routing (Inbox / Queue / Archive) arrives with the Inbox (M4).
struct PodcastDetailView: View {
    let client: APIClient
    let item: LibraryItem

    @Environment(Player.self) private var player
    @State private var detail: LibraryItem?
    @State private var progress: [ProgressKey: MediaProgress] = [:]
    @State private var errorMessage: String?

    private var podcast: LibraryItem { detail ?? item }

    private var episodes: [Episode] {
        (detail?.media.episodes ?? []).sorted { ($0.publishedAt ?? 0) > ($1.publishedAt ?? 0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 16) {
                    CoverView(item: podcast, client: client, pixelWidth: 400, cornerRadius: 12)
                        .frame(width: 96)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(podcast.title)
                            .font(.system(size: 24, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        if let count = detail?.media.episodes?.count ?? podcast.media.numEpisodes {
                            Text(count == 1 ? "1 episode" : "\(count) episodes")
                                .font(.system(size: 14))
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                }

                EpisodeRoutePicker(podcastID: item.id)

                if let description = podcast.media.metadata.description.map(Format.plainText), !description.isEmpty {
                    Text(description)
                        .font(.system(size: 14))
                        .lineLimit(4)
                        .foregroundStyle(Theme.text.opacity(0.85))
                }

                if let message = errorMessage {
                    RetryMessage(message: message) { await load() }
                }

                if !episodes.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Episodes")
                            .font(.system(size: 20, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                            .padding(.bottom, 4)
                        ForEach(episodes) { episode in
                            let isCurrent = player.isCurrent(item, episode: episode)
                            EpisodeRow(
                                episode: episode,
                                progress: progress[ProgressKey(itemID: podcast.id, episodeID: episode.id)],
                                isPlaying: isCurrent && player.isPlaying,
                                isDownloaded: player.downloads.state(of: ProgressKey(itemID: item.id, episodeID: episode.id)) == .done
                            ) {
                                if isCurrent {
                                    player.togglePlayPause()
                                } else {
                                    Task { await player.play(item, episode: episode) }
                                }
                            }
                            .contextMenu {
                                QueueActions(item: item, episode: episode)
                                DownloadActions(item: item, episode: episode)
                            }
                            Divider().overlay(Theme.surface)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(Theme.background)
        .inlineNavigationTitle(podcast.title)
        .task { await load() }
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

private struct EpisodeRow: View {
    let episode: Episode
    let progress: MediaProgress?
    let isPlaying: Bool
    let isDownloaded: Bool
    let play: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(episode.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(progress?.isFinished == true ? Theme.tertiary : Theme.text)
                    .lineLimit(2)
                HStack(spacing: 4) {
                    if isDownloaded {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(Theme.positive)
                            .accessibilityLabel("Downloaded")
                    }
                    Text(meta)
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondary)
            }
            Spacer()
            if let tag {
                Text(tag)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .foregroundStyle(progress?.isFinished == true ? Theme.tertiary : Theme.text)
                    .background(progress?.isFinished == true ? .clear : Theme.raised, in: .rect(cornerRadius: 6))
            }
            Button(action: play) {
                Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlaying ? "Pause \(episode.title)" : "Play \(episode.title)")
        }
        .frame(minHeight: 64)
    }

    private var meta: String {
        [episode.publishedDate.map(Format.day), episode.duration.map(Format.duration)]
            .compactMap(\.self)
            .joined(separator: " · ")
    }

    private var tag: String? {
        guard let progress else { return nil }
        return progress.isFinished ? "Played" : Format.duration(progress.remaining) + " left"
    }
}

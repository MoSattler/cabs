import SwiftUI

/// A book's or an episode's cover as the lists show it, after Castro's: the download's
/// percentage while it arrives, a corner mark once it is on the device, and a badge for its state.
struct EntryCover: View {
    /// The badge at the cover's top leading corner.
    enum Mark {
        case playing, paused, queued, played
        /// Waiting in the Inbox: Castro's blue dot.
        case inbox

        var symbol: String {
            switch self {
            case .playing: "waveform"
            case .paused: "pause.fill"
            case .queued: "arrow.turn.down.right"
            case .played: "checkmark"
            case .inbox: "circle.fill"
            }
        }

        var label: String {
            switch self {
            case .playing: "Playing"
            case .paused: "Paused"
            case .queued: "In the Queue"
            case .played: "Played"
            case .inbox: "In the Inbox"
            }
        }

        var colors: (symbol: Color, badge: Color) {
            self == .inbox ? (.white, Theme.inbox) : (Theme.onAccent, Theme.accent)
        }
    }

    let entry: MediaEntry
    let client: APIClient
    var download: DownloadManager.State = .none
    var mark: Mark?
    var side: CGFloat = 72

    var body: some View {
        CoverView(item: entry.item, client: client, pixelWidth: 300, cornerRadius: 8, episodeID: entry.episode?.id, episode: entry.episode)
            .frame(width: side, height: side)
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
                case .done: corner("arrow.down").accessibilityLabel("Downloaded")
                case .failed: corner("exclamationmark").accessibilityLabel("Download failed")
                case .waiting(let wait): corner(wait.symbol).accessibilityLabel(wait.label)
                case .none, .downloading: EmptyView()
                }
            }
            .clipShape(.rect(cornerRadius: 8))
            .overlay(alignment: .topLeading) {
                if let mark {
                    Image(systemName: mark.symbol)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(mark.colors.symbol)
                        .frame(width: 22, height: 22)
                        .background(mark.colors.badge, in: .circle)
                        .offset(x: -5, y: -5)
                        .accessibilityLabel(mark.label)
                }
            }
    }

    private func corner(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(.white)
            .padding(3)
            .frame(width: 26, height: 26, alignment: .bottomTrailing)
            .background(.black, in: CornerTriangle())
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

/// One entry of the Inbox or of a podcast's episode list, after Castro's: cover, title, length
/// and date, and the start of its description. Tapping it shows its actions below it; the
/// chevron opens its own screen.
///
/// The actions are part of this row, which grows to show them. These lists can be hundreds of
/// rows long, and a List that gets a row inserted far down loses its place.
///
/// `toggle` changes `isExpanded` without an animation: the list gives the row its new height
/// at once, and an animated change makes the entry drift to its place inside it.
struct EntryRow: View {
    let entry: MediaEntry
    let client: APIClient
    var download: DownloadManager.State = .none
    var mark: EntryCover.Mark?
    let isExpanded: Bool
    /// What the row offers once tapped.
    var actions: [RowActionBar.Action] = []
    /// Whether the actions pop in; see `RowActionBar.popsIn`.
    var actionsPopIn = true
    let toggle: () -> Void

    @Environment(\.openEntry) private var openEntry

    var body: some View {
        VStack(spacing: 0) {
            summary
            if isExpanded, !actions.isEmpty {
                RowActionBar(actions: actions, popsIn: actionsPopIn)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
            }
        }
    }

    private var summary: some View {
        HStack(spacing: 12) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: 14) {
                    EntryCover(entry: entry, client: client, download: download, mark: mark)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.title)
                            .font(.headline)
                            .foregroundStyle(mark == .played ? Theme.secondary : Theme.text)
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

            DetailsButton(title: entry.title) { openEntry(entry) }
        }
        .padding(12)
        .background(isExpanded ? Theme.surface : .clear, in: .rect(cornerRadius: 18))
    }

    /// "47m • Today" for an episode, "7h 02m • Jane Austen" for a book.
    private var meta: String {
        [entry.duration.map(Format.duration), entry.origin].compactMap(\.self).joined(separator: " • ")
    }
}

/// An episode that so far is only in the podcast's feed, shown like the server's own. Tapping
/// it shows its actions; the server fetches it before any of them happens.
struct FeedEpisodeRow: View {
    let episode: FeedEpisode
    let podcast: LibraryItem
    let client: APIClient
    var state: EpisodeFetcher.State?
    let isExpanded: Bool
    var actions: [RowActionBar.Action] = []
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: 14) {
                    CoverView(item: podcast, client: client, pixelWidth: 300, cornerRadius: 8)
                        .frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(episode.title)
                            .font(.headline)
                            .lineLimit(2)
                        Text(episode.details)
                            .font(.subheadline)
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                        status
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Hides actions" : "Shows actions")
            .padding(12)
            .background(isExpanded ? Theme.surface : .clear, in: .rect(cornerRadius: 18))

            if isExpanded, !actions.isEmpty {
                RowActionBar(actions: actions)
                    .padding(.top, 8)
                    .padding(.bottom, 10)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch state {
        case .fetching:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Your server is fetching it…")
            }
            .font(.subheadline)
            .foregroundStyle(Theme.secondary)
        case .failed(let message):
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Theme.accent)
                .lineLimit(3)
        case nil:
            if let description = episode.descriptionPlain {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
            }
        }
    }
}

/// What an entry's chevron opens: the episode's own screen, or the book's.
struct EntryScreen: View {
    let entry: MediaEntry
    let client: APIClient

    var body: some View {
        if let episode = entry.episode {
            EpisodeDetailView(client: client, podcast: entry.item, episode: episode)
        } else {
            LibraryItemScreen(item: entry.item, client: client)
        }
    }
}

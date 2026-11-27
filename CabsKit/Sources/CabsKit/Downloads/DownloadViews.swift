import SwiftUI

/// Download, show progress, retry, or remove a download, for a book or one episode.
struct DownloadButton: View {
    let item: LibraryItem
    var episode: Episode?
    var size: CGFloat = 54

    @Environment(Player.self) private var player
    @State private var errorMessage: String?

    private var key: ProgressKey { ProgressKey(itemID: item.id, episodeID: episode?.id) }

    var body: some View {
        let state = player.downloads.state(of: key)
        Group {
            switch state {
            case .none:
                Button { start() } label: { icon("arrow.down") }
                    .accessibilityLabel("Download")
            case .downloading(let fraction):
                Button { player.downloads.delete(key) } label: {
                    ZStack {
                        Circle().stroke(Theme.hairline, lineWidth: 3)
                        Circle().trim(from: 0, to: max(fraction, 0.03)).stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                        Image(systemName: "stop.fill").font(.system(size: 9))
                    }
                    .frame(width: 22, height: 22)
                    .frame(width: size, height: size)
                    .background(Theme.raised, in: .rect(cornerRadius: 14))
                }
                .accessibilityLabel("Downloading, \(Format.percent(fraction)). Stop")
            case .failed:
                Button { Task { await player.downloads.retry(key) } } label: { icon("exclamationmark.arrow.circlepath", tint: Theme.accent) }
                    .accessibilityLabel("Download stopped. Try again")
            case .done:
                Menu {
                    Button(role: .destructive) { player.downloads.delete(key) } label: {
                        Label("Remove Download", systemImage: "trash")
                    }
                } label: { icon("checkmark", tint: Theme.positive) }
                .menuIndicator(.hidden)
                .accessibilityLabel("Downloaded. Download options")
            }
        }
        .buttonStyle(.plain)
        .alert("Can't download", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func start() {
        Task {
            do {
                try await player.downloads.download(item, episode: episode)
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func icon(_ symbol: String, tint: Color = Theme.text) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(Theme.raised, in: .rect(cornerRadius: 14))
    }
}

/// Download / Remove Download for context menus.
struct DownloadActions: View {
    let item: LibraryItem
    var episode: Episode?

    @Environment(Player.self) private var player

    var body: some View {
        let key = ProgressKey(itemID: item.id, episodeID: episode?.id)
        switch player.downloads.state(of: key) {
        case .none:
            Button { Task { try? await player.downloads.download(item, episode: episode) } } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
        case .failed:
            Button { Task { await player.downloads.retry(key) } } label: {
                Label("Retry Download", systemImage: "arrow.clockwise")
            }
            Button(role: .destructive) { player.downloads.delete(key) } label: {
                Label("Remove Download", systemImage: "trash")
            }
        case .downloading, .done:
            Button(role: .destructive) { player.downloads.delete(key) } label: {
                Label("Remove Download", systemImage: "trash")
            }
        }
    }
}

/// Finished downloads with their sizes, for the account sheet.
struct DownloadsSection: View {
    @Environment(Player.self) private var player

    var body: some View {
        let downloads = player.downloads.completed
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Downloads").font(.headline.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if !downloads.isEmpty {
                    Text(ByteCountFormatter.string(fromByteCount: player.downloads.totalBytes, countStyle: .file))
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                }
            }
            if downloads.isEmpty {
                Text("Download books and episodes to listen without a connection. Tap a download to play it.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(downloads) { download in
                        HStack {
                            Button {
                                Task { await player.play(download.entry.item, episode: download.entry.episode) }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "play.circle.fill")
                                        .font(.system(size: 26))
                                        .foregroundStyle(Theme.accent)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(download.entry.title).font(.subheadline.weight(.medium)).lineLimit(1)
                                        if let subtitle = download.entry.subtitle {
                                            Text(subtitle).font(.footnote).foregroundStyle(Theme.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Plays the download")
                            Text(ByteCountFormatter.string(fromByteCount: download.bytes, countStyle: .file))
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(Theme.secondary)
                            Button { player.downloads.delete(download.id) } label: {
                                Image(systemName: "trash").frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.accent)
                            .accessibilityLabel("Remove download of \(download.entry.title)")
                        }
                        .frame(minHeight: 52)
                    }
                }
                .padding(.horizontal, 14)
                .background(Theme.surface, in: .rect(cornerRadius: 14))
            }
        }
    }
}

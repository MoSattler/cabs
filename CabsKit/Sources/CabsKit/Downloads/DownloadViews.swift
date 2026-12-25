import SwiftUI

/// Whether a book is on the device. The Queue decides that: what is in the Queue is downloaded,
/// and nothing else is, so this shows the state and offers only to try again.
struct DownloadStatus: View {
    let item: LibraryItem
    var size: CGFloat = 54

    @Environment(Player.self) private var player

    var body: some View {
        let key = ProgressKey(itemID: item.id)
        switch player.downloads.state(of: key) {
        case .none:
            EmptyView()
        case .downloading(let fraction):
            ZStack {
                Circle().stroke(Theme.hairline, lineWidth: 3)
                Circle().trim(from: 0, to: max(fraction, 0.03)).stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
            }
            .frame(width: 22, height: 22)
            .frame(width: size, height: size)
            .background(Theme.raised, in: .rect(cornerRadius: 14))
            .accessibilityElement()
            .accessibilityLabel("Downloading, \(Format.percent(fraction))")
        case .waiting(let wait):
            icon(wait.symbol, tint: Theme.secondary)
                .accessibilityElement()
                .accessibilityLabel(wait.label)
        case .failed:
            Button { Task { await player.downloads.retry(key) } } label: { icon("exclamationmark.arrow.circlepath", tint: Theme.accent) }
                .buttonStyle(.plain)
                .accessibilityLabel("Download stopped. Try again")
        case .done:
            icon("checkmark", tint: Theme.positive)
                .accessibilityElement()
                .accessibilityLabel("Downloaded")
        }
    }

    private func icon(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(Theme.raised, in: .rect(cornerRadius: 14))
    }
}

/// What a waiting download says, and its symbol, as Castro's "Waiting for Wi-Fi".
extension DownloadManager.Wait {
    var label: String {
        switch self {
        case .wifi: "Waiting for Wi-Fi"
        case .connection: "Waiting for a connection"
        case .lowDataMode: "Paused for Low Data Mode"
        }
    }

    var symbol: String {
        switch self {
        case .wifi: "wifi"
        case .connection: "wifi.slash"
        case .lowDataMode: "hourglass"
        }
    }
}

/// Whether downloads may use mobile data, and what is on the device, with sizes: for the
/// account sheet, and for playing without the server.
struct DownloadsSection: View {
    @Environment(Player.self) private var player

    var body: some View {
        @Bindable var manager = player.downloads
        let downloads = manager.completed
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Downloads").font(.headline.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if !downloads.isEmpty {
                    Text(ByteCountFormatter.string(fromByteCount: manager.totalBytes, countStyle: .file))
                        .font(.footnote)
                        .foregroundStyle(Theme.secondary)
                }
            }
            #if os(iOS)
            Toggle("Download over cellular", isOn: $manager.overCellular)
                .font(.subheadline)
                .foregroundStyle(Theme.secondary)
                .frame(minHeight: 48)
                .padding(.horizontal, 14)
                .background(Theme.surface, in: .rect(cornerRadius: 14))
            #endif
            if downloads.isEmpty {
                Text("What is in the Queue is kept on this device, for listening without a connection.")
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

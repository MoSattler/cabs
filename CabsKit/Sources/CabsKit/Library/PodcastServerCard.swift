import SwiftUI

/// What Audiobookshelf itself does for a podcast, as its web app's Schedule tab has it: whether
/// it follows the feed, when it checks, how much it downloads and keeps, and a check right now.
/// A change is sent as it is made. The settings are shown to accounts that may update, the check
/// to admins.
struct PodcastServerCard: View {
    let client: APIClient
    /// The podcast as the server last gave it.
    let podcast: LibraryItem
    let abilities: APIClient.Abilities
    /// Called after a change, to read the podcast again.
    let reload: () async -> Void
    /// Called with the number of new episodes a check found: the server is fetching them.
    let found: (Int) -> Void

    @State private var settings: PodcastServerSettings
    @State private var isChecking = false
    @State private var note: String?
    @State private var errorMessage: String?

    static let schedules: [(name: String, cron: String)] = [
        ("Every hour", "0 * * * *"),
        ("Every 3 hours", "0 */3 * * *"),
        ("Every 6 hours", "0 */6 * * *"),
        ("Every 12 hours", "0 */12 * * *"),
        ("Every day", "0 0 * * *"),
    ]
    static let perCheck = [1, 3, 5, 10, 0]
    static let kept = [0, 5, 10, 25, 50, 100]

    init(client: APIClient, podcast: LibraryItem, abilities: APIClient.Abilities, reload: @escaping () async -> Void, found: @escaping (Int) -> Void) {
        self.client = client
        self.podcast = podcast
        self.abilities = abilities
        self.reload = reload
        self.found = found
        _settings = State(initialValue: PodcastServerSettings(of: podcast))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Schedule")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondary)
            if feed == nil {
                // Put there as files: nothing for the server to follow.
                Text("Podcast does not have an RSS feed")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondary)
            } else {
                controls
            }
            if let errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(Theme.accent)
            }
        }
        .padding(14)
        .background(Theme.surface, in: .rect(cornerRadius: 16))
        // The server's word after a change, or after someone changed it elsewhere.
        .onChange(of: PodcastServerSettings(of: podcast)) { _, current in settings = current }
    }

    private var feed: String? { podcast.media.metadata.feedUrl?.nonEmpty }

    @ViewBuilder
    private var controls: some View {
        if abilities.canUpdate { pickers }
        if abilities.isAdmin { checkNow }
        if let feed {
            Text(feed)
                .font(.caption)
                .foregroundStyle(Theme.tertiary)
                .lineLimit(2)
                .textSelection(.enabled)
                .accessibilityLabel("Feed: \(feed)")
        }
    }

    @ViewBuilder
    private var pickers: some View {
        Toggle("Auto Download Episodes", isOn: binding(\.autoDownloadEpisodes))
            .font(.subheadline)
            .tint(Theme.accent)
            .frame(minHeight: 44)
        if settings.autoDownloadEpisodes {
            Divider().overlay(Theme.hairline)
            row("Interval") {
                Picker("Interval", selection: binding(\.autoDownloadSchedule)) {
                    ForEach(Self.schedules, id: \.cron) { Text($0.name).tag($0.cron) }
                    if !Self.schedules.contains(where: { $0.cron == settings.autoDownloadSchedule }) {
                        // Set in the web app: kept as it is unless another is chosen.
                        Text("Custom (\(settings.autoDownloadSchedule))").tag(settings.autoDownloadSchedule)
                    }
                }
            }
        }
        Divider().overlay(Theme.hairline)
        row("Max new episodes to download per check") {
            Picker("Max new episodes to download per check", selection: binding(\.maxNewEpisodesToDownload)) {
                ForEach(Self.choices(Self.perCheck, with: settings.maxNewEpisodesToDownload), id: \.self) { count in
                    Text(count == 0 ? "Unlimited" : "\(count)").tag(count)
                }
            }
        }
        Divider().overlay(Theme.hairline)
        row("Max episodes to keep") {
            Picker("Max episodes to keep", selection: binding(\.maxEpisodesToKeep)) {
                ForEach(Self.choices(Self.kept, with: settings.maxEpisodesToKeep), id: \.self) { count in
                    Text(count == 0 ? "Unlimited" : "\(count)").tag(count)
                }
            }
        }
        if settings.maxEpisodesToKeep > 0 {
            Text("After a new episode is auto-downloaded this will delete the oldest episode if you have more than \(settings.maxEpisodesToKeep) episodes.")
                .font(.footnote)
                .foregroundStyle(Theme.secondary)
        }
    }

    @ViewBuilder
    private var checkNow: some View {
        if abilities.canUpdate { Divider().overlay(Theme.hairline) }
        HStack(spacing: 10) {
            Button("Check & Download New Episodes") { Task { await check() } }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .disabled(isChecking)
            if isChecking { ProgressView() }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        if let line = note ?? lastCheck {
            Text(line).font(.footnote).foregroundStyle(Theme.secondary)
        }
    }

    private var lastCheck: String? {
        podcast.media.lastEpisodeCheck.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
            .map { "Last checked \($0.formatted(.relative(presentation: .named)))." }
    }

    /// The choices on offer plus the server's own value, should it be another.
    static func choices(_ offered: [Int], with current: Int) -> [Int] {
        offered.contains(current) ? offered : (offered + [current])
    }

    private func row<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(label).font(.subheadline)
            Spacer()
            control()
                .labelsHidden()
                .pickerStyle(.menu)
        }
        .frame(minHeight: 44)
    }

    /// A control's value: changing it sends the change to the server.
    private func binding<Value: Equatable>(_ keyPath: WritableKeyPath<PodcastServerSettings, Value>) -> Binding<Value> {
        Binding(get: { settings[keyPath: keyPath] }, set: { value in
            guard settings[keyPath: keyPath] != value else { return }
            settings[keyPath: keyPath] = value
            let wanted = settings
            Task { await save(wanted) }
        })
    }

    private func save(_ wanted: PodcastServerSettings) async {
        do {
            try await client.updatePodcast(podcast.id, to: wanted)
            errorMessage = nil
            await reload()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            // Not changed: show what the server has.
            settings = PodcastServerSettings(of: podcast)
        }
    }

    private func check() async {
        isChecking = true
        defer { isChecking = false }
        do {
            let count = try await client.checkNewEpisodes(of: podcast.id, limit: settings.maxNewEpisodesToDownload)
            errorMessage = nil
            note = count == 0 ? "No new episodes found" : count == 1 ? "1 new episode found" : "\(count) new episodes found"
            if count > 0 { found(count) }
            await reload()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

import SwiftUI

/// Entry view: Connect when signed out, the tabs when signed in.
public struct RootView: View {
    private let app: AppModel

    public init(app: AppModel) {
        self.app = app
    }

    public var body: some View {
        Group {
            switch app.phase {
            case .restoring:
                Theme.background.ignoresSafeArea()
            case .signedOut(let notice):
                ConnectView(app: app, notice: notice)
            case .signedIn(let client):
                MainTabView(app: app, client: client)
                    .id(client.id)
            }
        }
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .task { await app.restore() }
    }
}

struct MainTabView: View {
    let app: AppModel
    let client: APIClient

    @State private var player: Player
    @State private var inbox: InboxStore
    @State private var showsPlayer = false
    @Environment(\.scenePhase) private var scenePhase

    init(app: AppModel, client: APIClient) {
        self.app = app
        self.client = client
        let queue = QueueStore(fileURL: QueueStore.file(userID: client.userID))
        let downloads = DownloadManager(
            client: client,
            root: DownloadManager.root(userID: client.userID),
            configuration: DownloadManager.backgroundConfiguration(userID: client.userID)
        )
        let outbox = ProgressOutbox(fileURL: ProgressOutbox.file(userID: client.userID))
        _player = State(initialValue: Player(client: client, queue: queue, downloads: downloads, outbox: outbox))
        _inbox = State(initialValue: InboxStore(fileURL: InboxStore.file(userID: client.userID)))
    }

    var body: some View {
        TabView {
            QueueView(client: client)
                .miniPlayerInset(client: client) { showsPlayer = true }
            .tabItem { Label("Queue", systemImage: "list.bullet") }

            InboxView(client: client, refresh: refreshInbox)
                .miniPlayerInset(client: client) { showsPlayer = true }
                .tabItem { Label("Inbox", systemImage: "tray") }
                .badge(inbox.visibleEntries(hiding: player.queue).count)

            LibraryView(app: app, client: client)
                .miniPlayerInset(client: client) { showsPlayer = true }
                .tabItem { Label("Library", systemImage: "books.vertical") }

            SearchView(client: client)
                .miniPlayerInset(client: client) { showsPlayer = true }
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
        }
        .environment(player)
        .environment(inbox)
        .fullScreen(isPresented: $showsPlayer) {
            PlayerView(client: client).environment(player)
        }
        .task { await refreshInbox() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshInbox() } }
        }
        .alert("Can't play this", isPresented: Binding(get: { player.errorMessage != nil }, set: { if !$0 { player.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.errorMessage ?? "")
        }
        // Signed out or session expired: stop the audio, which plays from public session URLs.
        .onDisappear {
            player.downloads.stop()
            Task { await player.stop() }
        }
    }

    /// On launch and foreground: sends positions recorded offline, then checks for new books
    /// and episodes. Offline or a server hiccup just means nothing new this time.
    private func refreshInbox() async {
        await player.outbox.flush(client: client)
        try? await inbox.refresh(client: client, queue: player.queue)
    }
}

/// A tab with nothing in it yet: large title (when given) plus a centred message.
struct EmptyStateView: View {
    let title: String?
    let symbol: String
    let heading: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title { ScreenTitle(title) }
            VStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(Theme.tertiary)
                    .accessibilityHidden(true)
                Text(heading)
                    .font(.headline.weight(.semibold))
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .screenBackground()
    }
}

/// The 34 pt bold title at the top of each tab, with an optional trailing control.
struct ScreenTitle<Trailing: View>: View {
    let title: String
    let trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack {
            Text(title)
                .font(.largeTitle.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }
}

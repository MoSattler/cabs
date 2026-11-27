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
            case .signedIn(let session):
                MainTabView(app: app, session: session)
                    .id(session.id)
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
    let session: Session

    @State private var showsPlayer = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let client = session.client
        let player = session.player
        TabView {
            QueueView(client: client)
                .miniPlayerInset(client: client) { showsPlayer = true }
                .tabItem { Label("Queue", systemImage: "list.bullet") }

            InboxView(client: client, refresh: session.refresh)
                .miniPlayerInset(client: client) { showsPlayer = true }
                .tabItem { Label("Inbox", systemImage: "tray") }
                .badge(session.inbox.visibleEntries(hiding: session.queue).count)

            LibraryView(app: app, client: client)
                .miniPlayerInset(client: client) { showsPlayer = true }
                .tabItem { Label("Library", systemImage: "books.vertical") }

            SearchView(client: client)
                .miniPlayerInset(client: client) { showsPlayer = true }
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
        }
        .environment(player)
        .environment(session.inbox)
        .environment(session.shows)
        .fullScreen(isPresented: $showsPlayer) {
            PlayerView(client: client).environment(player)
        }
        .task { await session.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await session.refresh() } }
        }
        .alert("Can't play this", isPresented: Binding(get: { player.errorMessage != nil }, set: { if !$0 { player.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.errorMessage ?? "")
        }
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

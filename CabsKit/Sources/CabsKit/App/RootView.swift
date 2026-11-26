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
    @State private var showsPlayer = false

    init(app: AppModel, client: APIClient) {
        self.app = app
        self.client = client
        _player = State(initialValue: Player(client: client))
    }

    var body: some View {
        TabView {
            EmptyStateView(
                title: "Queue",
                symbol: "list.bullet",
                heading: "Nothing up next",
                message: "Books and episodes you queue play here in order."
            )
            .miniPlayerInset(client: client) { showsPlayer = true }
            .tabItem { Label("Queue", systemImage: "list.bullet") }

            EmptyStateView(
                title: "Inbox",
                symbol: "tray",
                heading: "Inbox zero",
                message: "New episodes from your podcasts and books added to your libraries show up here."
            )
            .miniPlayerInset(client: client) { showsPlayer = true }
            .tabItem { Label("Inbox", systemImage: "tray") }

            LibraryView(app: app, client: client)
                .miniPlayerInset(client: client) { showsPlayer = true }
                .tabItem { Label("Library", systemImage: "books.vertical") }
        }
        .environment(player)
        .fullScreen(isPresented: $showsPlayer) {
            PlayerView(client: client).environment(player)
        }
        .alert("Can't play this", isPresented: Binding(get: { player.errorMessage != nil }, set: { if !$0 { player.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(player.errorMessage ?? "")
        }
        // Signed out or session expired: stop the audio, which plays from public session URLs.
        .onDisappear { Task { await player.stop() } }
    }
}

/// A tab with nothing in it yet: large title plus a centred message.
struct EmptyStateView: View {
    let title: String
    let symbol: String
    let heading: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScreenTitle(title)
            VStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(Theme.tertiary)
                    .accessibilityHidden(true)
                Text(heading)
                    .font(.system(size: 17, weight: .semibold))
                Text(message)
                    .font(.system(size: 14))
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
                .font(.system(size: 34, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            trailing
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }
}

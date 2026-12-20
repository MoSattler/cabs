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
    /// Counts the times the player finished opening or closing.
    @State private var playerSettled = 0
    @State private var tab = Tab.queue
    @State private var libraryPath = NavigationPath()

    enum Tab { case queue, inbox, library, search }
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let client = session.client
        let player = session.player
        TabView(selection: $tab) {
            QueueView(client: client, sync: session.syncQueue) { tab = .library }
                .miniPlayerInset(client: client) { showsPlayer = true }
                .environment(\.openInLibrary, openInLibrary)
                .tabItem { Label("Queue", systemImage: Theme.queueSymbol) }
                .tag(Tab.queue)

            InboxView(client: client, refresh: session.refresh)
                .miniPlayerInset(client: client) { showsPlayer = true }
                .environment(\.openInLibrary, openInLibrary)
                .tabItem { Label("Inbox", systemImage: "tray") }
                .tag(Tab.inbox)
                .badge(session.inbox.visibleEntries(hiding: session.queue).count)

            LibraryView(app: app, client: client, path: $libraryPath)
                .miniPlayerInset(client: client) { showsPlayer = true }
                .tabItem { Label("Library", systemImage: "books.vertical") }
                .tag(Tab.library)

            // Search finds podcasts to add, which only admins may.
            if session.abilities.abilities.isAdmin {
                SearchView(client: client)
                    .miniPlayerInset(client: client) { showsPlayer = true }
                    .environment(\.openInLibrary, openInLibrary)
                    .tabItem { Label("Search", systemImage: "magnifyingglass") }
                    .tag(Tab.search)
            }
        }
        .miniPlayerAccessory(client: client, player: player) { showsPlayer = true }
        .environment(player)
        .environment(session.inbox)
        .environment(session.shows)
        .environment(session.feeds)
        .environment(session.fetcher)
        .environment(session.unsubscriber)
        .environment(session.abilities)
        // A sheet, so the player can be swiped down as well as closed with its button.
        .sheet(isPresented: $showsPlayer, onDismiss: { playerSettled += 1 }) {
            PlayerView(client: client)
                .environment(player)
                .presentationDragIndicator(.visible)
        }
        // As in Castro: a tap from the phone when the player starts to open, and another when
        // it has arrived, open or closed. Both are the strongest single tap there is. The
        // player itself gives the one for starting to close: `showsPlayer` only changes when
        // the player is gone.
        .sensoryFeedback(trigger: showsPlayer) { _, shows in shows ? .impact(weight: .heavy) : nil }
        .sensoryFeedback(.impact(weight: .heavy), trigger: playerSettled)
        .task(id: showsPlayer) {
            // A sheet reports when it is gone (onDismiss) but not when it is up: this is the
            // length of its rise.
            guard showsPlayer, (try? await Task.sleep(for: .milliseconds(400))) != nil else { return }
            playerSettled += 1
        }
        // The player screen is about what's loaded; with nothing loaded it closes.
        .onChange(of: player.loaded == nil) { _, isEmpty in
            if isEmpty { showsPlayer = false }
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

    /// A podcast opened from another tab: the Library shows it on top of its list.
    private func openInLibrary(_ podcast: LibraryItem) {
        libraryPath = NavigationPath([podcast])
        tab = .library
    }
}

import Observation
import SwiftUI

/// Takes podcasts off the server, and with each one everything this device holds of it. The
/// tabs watch `removed` to take it off their lists.
@MainActor
@Observable
final class Unsubscriber {
    /// The ids of the podcasts removed since sign-in. The server never gives an id out again.
    private(set) var removed: Set<String> = []
    private let client: APIClient
    private let inbox: InboxStore
    private let player: Player
    private let fetcher: EpisodeFetcher

    init(client: APIClient, inbox: InboxStore, player: Player, fetcher: EpisodeFetcher) {
        self.client = client
        self.inbox = inbox
        self.player = player
        self.fetcher = fetcher
    }

    /// Nothing changes on this device unless the server removed it.
    func unsubscribe(_ podcastID: String, deletingFiles: Bool) async throws {
        try await client.removeItem(podcastID, deletingFiles: deletingFiles)
        fetcher.forget(podcastID)
        // Out of the player, the Queue (and so the downloads) and the Inbox.
        let held = (player.queue.entries + inbox.entries).map(\.id) + [player.currentKey].compactMap(\.self)
        for key in Set(held) where key.itemID == podcastID {
            await player.drop(key)
        }
        removed.insert(podcastID)
    }
}

/// The end of a podcast's settings: removing it from the server, with or without its episodes.
/// Shown to accounts the server lets delete.
struct UnsubscribeCard: View {
    let client: APIClient
    let podcast: LibraryItem
    /// Called once the podcast is gone.
    let done: () -> Void

    @Environment(Unsubscriber.self) private var unsubscriber
    @State private var canDelete = false
    @State private var isAsking = false
    @State private var isRemoving = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if canDelete {
                Button(role: .destructive) { isAsking = true } label: {
                    HStack(spacing: 10) {
                        Text("Unsubscribe")
                        if isRemoving { ProgressView() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(isRemoving)
                .confirmationDialog("Unsubscribe from \(podcast.title)?", isPresented: $isAsking, titleVisibility: .visible) {
                    Button("Delete Episodes Too", role: .destructive) { remove(deletingFiles: true) }
                    Button("Keep Episodes") { remove(deletingFiles: false) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("It is removed from your server for everyone. If you keep the episodes, their files stay there, and a later library scan brings the podcast back.")
                }
                if let errorMessage {
                    Text(errorMessage).font(.footnote).foregroundStyle(Theme.accent)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, canDelete ? 4 : 0)
        .background(Theme.surface, in: .rect(cornerRadius: 16))
        .task { canDelete = (try? await client.canDelete()) ?? canDelete }
    }

    private func remove(deletingFiles: Bool) {
        isRemoving = true
        Task {
            defer { isRemoving = false }
            do {
                try await unsubscriber.unsubscribe(podcast.id, deletingFiles: deletingFiles)
                done()
            } catch {
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

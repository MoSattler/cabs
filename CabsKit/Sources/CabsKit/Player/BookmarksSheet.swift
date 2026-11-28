import SwiftUI

/// A book's bookmarks: add one where you are, jump to one, remove one. They live on the server,
/// so they show up in Audiobookshelf's other apps too.
struct BookmarksSheet: View {
    let client: APIClient
    let itemID: String
    let timeline: Timeline

    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var bookmarks: [Bookmark] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Bookmarks").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
                    .font(.callout.weight(.semibold))
                    .frame(minHeight: 44)
            }
            Button {
                Task { await add() }
            } label: {
                Label("Bookmark \(Format.clock(player.currentTime))", systemImage: "bookmark.fill")
                    .font(.callout.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Theme.onAccent)
                    .background(Theme.accent, in: .rect(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add bookmark at \(Format.clock(player.currentTime))")

            if let errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(Theme.accent)
            }
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if bookmarks.isEmpty {
                Text("No bookmarks in this book yet.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(bookmarks) { bookmark in
                            HStack {
                                Button {
                                    Task { await player.seek(to: Double(bookmark.time)) }
                                    dismiss()
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(bookmark.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                            Text(Format.clock(Double(bookmark.time)))
                                                .font(.footnote.monospacedDigit())
                                                .foregroundStyle(Theme.secondary)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Jumps to this bookmark")
                                Button {
                                    Task { await remove(bookmark) }
                                } label: {
                                    Image(systemName: "trash").frame(width: 44, height: 44)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(Theme.accent)
                                .accessibilityLabel("Remove bookmark \(bookmark.title)")
                            }
                            .frame(minHeight: 52)
                            Divider().overlay(Theme.hairline)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Theme.surface)
        .foregroundStyle(Theme.text)
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
        .task { await load() }
    }

    private func load() async {
        defer { isLoading = false }
        await run { bookmarks = try await client.bookmarks(itemID: itemID) }
    }

    private func add() async {
        let time = Int(player.currentTime)
        guard !bookmarks.contains(where: { $0.time == time }) else { return }
        let title = timeline.chapter(at: Double(time))?.title ?? "Bookmark"
        await run {
            let bookmark = try await client.addBookmark(itemID: itemID, time: time, title: title)
            bookmarks = (bookmarks + [bookmark]).sorted { $0.time < $1.time }
        }
    }

    private func remove(_ bookmark: Bookmark) async {
        await run {
            try await client.removeBookmark(bookmark)
            bookmarks.removeAll { $0.id == bookmark.id }
        }
    }

    private func run(_ work: () async throws -> Void) async {
        do {
            try await work()
            errorMessage = nil
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

import SwiftUI

/// Library tab. M0 lists the server's libraries; covers, shelves and detail screens come in M1.
struct LibraryView: View {
    let app: AppModel
    let client: APIClient

    @State private var libraries: [Library] = []
    @State private var loadError: String?
    @State private var isLoading = true
    @State private var showsAccount = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScreenTitle("Library") {
                Button {
                    showsAccount = true
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(Theme.positive).frame(width: 8, height: 8)
                        Text(client.serverURL.host() ?? "Server")
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(Theme.raised, in: .capsule)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Server and account")
            }
            content
        }
        .screenBackground()
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $showsAccount) {
            AccountSheet(app: app, client: client)
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && libraries.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let loadError, libraries.isEmpty {
            VStack(spacing: 12) {
                Text(loadError)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
                Button("Try again") { Task { await load() } }
                    .font(.system(size: 15, weight: .semibold))
                    .frame(minHeight: 44)
            }
            .padding(.horizontal, 40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if libraries.isEmpty {
            Text("This server has no libraries you can see.")
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(libraries) { library in
                HStack(spacing: 14) {
                    Image(systemName: library.mediaType == .book ? "book.closed" : "mic")
                        .font(.system(size: 18))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 44)
                        .background(Theme.raised, in: .rect(cornerRadius: 10))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(library.name)
                            .font(.system(size: 16, weight: .semibold))
                        Text(library.mediaType == .book ? "Audiobooks" : "Podcasts")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .padding(.vertical, 4)
                .listRowBackground(Theme.background)
                .listRowSeparatorTint(Theme.hairline)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            libraries = try await client.libraries()
            loadError = nil
        } catch is CancellationError {
            return
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// Server and account details, with Sign out.
struct AccountSheet: View {
    let app: AppModel
    let client: APIClient

    @Environment(\.dismiss) private var dismiss
    @State private var isSigningOut = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("Account")
                    .font(.system(size: 20, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
                    .font(.system(size: 16, weight: .semibold))
                    .frame(minHeight: 44)
            }
            VStack(alignment: .leading, spacing: 0) {
                row("Server", client.serverURL.absoluteString)
                Divider().overlay(Theme.hairline)
                row("Signed in as", client.username)
            }
            .padding(.horizontal, 14)
            .background(Theme.surface, in: .rect(cornerRadius: 14))
            Button(role: .destructive) {
                isSigningOut = true
                Task { await app.signOut() }
            } label: {
                Text("Sign out")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Theme.raised, in: .rect(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.accent)
            .disabled(isSigningOut)
            Spacer()
        }
        .padding(20)
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .presentationDetents([.medium])
        .preferredColorScheme(.dark)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.secondary)
            Spacer()
            Text(value).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 15))
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }
}

import SwiftUI

/// A tab's navigation stack. Every screen in it is pushed by value onto one path: a book's or
/// podcast's screen with `NavigationLink(value:)`, an entry's own screen with `openEntry`.
/// (One way of pushing only: a screen pushed with `navigationDestination(item:)` came back on
/// top of the next screen pushed from it by value.)
struct TabStack<Root: View>: View {
    let client: APIClient
    @ViewBuilder let root: Root

    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            root
                .navigationDestination(for: LibraryItem.self) { LibraryItemScreen(item: $0, client: client) }
                .navigationDestination(for: MediaEntry.self) { EntryScreen(entry: $0, client: client) }
        }
        .environment(\.openEntry) { path.append($0) }
    }
}

extension EnvironmentValues {
    /// Opens a book's or an episode's own screen in the tab's navigation stack.
    @Entry var openEntry: @MainActor (MediaEntry) -> Void = { _ in }
}

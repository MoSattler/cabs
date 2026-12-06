import SwiftUI

/// A tab's navigation stack. Every screen in it is pushed by value onto one path: a book's or
/// podcast's screen with `NavigationLink(value:)`, an entry's own screen with `openEntry`.
/// (One way of pushing only: a screen pushed with `navigationDestination(item:)` came back on
/// top of the next screen pushed from it by value.)
struct TabStack<Root: View>: View {
    let client: APIClient
    /// The stack's screens, when the tab view keeps them because other tabs open screens in this
    /// one (the Library). Otherwise the stack keeps its own.
    let path: Binding<NavigationPath>?
    let root: Root

    @State private var ownPath = NavigationPath()

    init(client: APIClient, path: Binding<NavigationPath>? = nil, @ViewBuilder root: () -> Root) {
        self.client = client
        self.path = path
        self.root = root()
    }

    var body: some View {
        let path = path ?? $ownPath
        NavigationStack(path: path) {
            root
                .navigationDestination(for: LibraryItem.self) { LibraryItemScreen(item: $0, client: client) }
                .navigationDestination(for: MediaEntry.self) { EntryScreen(entry: $0, client: client) }
        }
        .environment(\.openEntry) { path.wrappedValue.append($0) }
    }
}

extension EnvironmentValues {
    /// Opens a book's or an episode's own screen in the tab's navigation stack.
    @Entry var openEntry: @MainActor (MediaEntry) -> Void = { _ in }
    /// Opens a podcast's screen in the Library tab, from the other tabs. Nil in the Library, where
    /// it opens in place.
    @Entry var openInLibrary: (@MainActor (LibraryItem) -> Void)? = nil
}

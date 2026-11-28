import SwiftUI

/// Tells its content whether the search field around it is in use, so a screen can give the
/// whole of itself to the search, as Castro does. `isSearching` can only be read from inside
/// the searchable view, which is why a screen wraps its list in this.
struct SearchAware<Content: View>: View {
    @Environment(\.isSearching) private var isSearching
    @ViewBuilder let content: (_ isSearching: Bool) -> Content

    var body: some View {
        content(isSearching)
    }
}

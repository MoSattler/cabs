import SwiftUI

/// The row of round buttons that opens under a tapped entry in the Queue and the Inbox, after
/// Castro's: evenly spread, popping in one after another.
struct RowActionBar: View {
    struct Action: Identifiable {
        /// What the button does, for VoiceOver: "Play", "Remove from Queue".
        let id: String
        let symbol: String
        /// Play, while what it plays is still on its way.
        let isLoading: Bool
        let run: () -> Void

        init(_ title: String, _ symbol: String, isLoading: Bool = false, run: @escaping () -> Void) {
            id = title
            self.symbol = symbol
            self.isLoading = isLoading
            self.run = run
        }
    }

    let actions: [Action]
    /// The buttons pop in one after another; without it they are there at once, ready to tap.
    var popsIn = true

    @State private var appeared = false

    private var shown: Bool { appeared || !popsIn }

    var body: some View {
        HStack(spacing: 0) {
            // By position: a button that changes from Play to Pause stays the same button.
            ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                Button(action: action.run) {
                    Image(systemName: action.symbol)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 52, height: 52)
                        .background(Theme.raised, in: .circle)
                        .overlay(Circle().strokeBorder(Theme.hairline))
                        .overlay { if action.isLoading { BufferingRing(lineWidth: 2.5) } }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(action.id)
                .accessibilityValue(action.isLoading ? "Loading" : "")
                .scaleEffect(shown ? 1 : 0.2)
                .opacity(shown ? 1 : 0)
                .animation(.spring(duration: 0.25, bounce: 0.25).delay(0.1 + Double(index) * 0.045), value: appeared)
                // Equal columns: evenly spread however many buttons there are.
                .frame(maxWidth: .infinity)
            }
        }
        .onAppear { appeared = true }
    }
}

/// One row of an entry list in which a tapped entry opens its actions below it. The actions
/// are a row of their own, so the list slides the entries beneath aside and the tapped entry
/// stays where it is.
struct EntryListRow: Identifiable {
    let entry: MediaEntry
    let isActions: Bool

    var id: String { "\(isActions ? "actions" : "entry")/\(entry.id.itemID)/\(entry.id.episodeID ?? "")" }

    static func rows(for entries: [MediaEntry], expanded: ProgressKey?) -> [EntryListRow] {
        entries.flatMap { entry in
            entry.id == expanded
                ? [EntryListRow(entry: entry, isActions: false), EntryListRow(entry: entry, isActions: true)]
                : [EntryListRow(entry: entry, isActions: false)]
        }
    }

    /// The position among the entries of the row at `offset` among `rows`.
    static func entryOffset(of offset: Int, in rows: [EntryListRow]) -> Int {
        rows.prefix(offset).count { !$0.isActions }
    }
}

/// The round chevron at the end of a Queue or Inbox entry: opens its book or podcast.
struct DetailsButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Theme.secondary)
                .frame(width: 30, height: 30)
                .background(Theme.hairline, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Details for \(title)")
    }
}

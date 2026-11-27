import SwiftUI

/// The row of round buttons that opens under a tapped entry in the Queue and the Inbox, after
/// Castro's.
struct RowActionBar: View {
    struct Action: Identifiable {
        /// What the button does, for VoiceOver: "Play", "Remove from Queue".
        let id: String
        let symbol: String
        let run: () -> Void

        init(_ title: String, _ symbol: String, run: @escaping () -> Void) {
            id = title
            self.symbol = symbol
            self.run = run
        }
    }

    let actions: [Action]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(actions) { action in
                Button(action: action.run) {
                    Image(systemName: action.symbol)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 54, height: 54)
                        .background(Theme.raised, in: .circle)
                        .overlay(Circle().strokeBorder(Theme.hairline))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(action.id)
                .frame(maxWidth: .infinity)
            }
        }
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

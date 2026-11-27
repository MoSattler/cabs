import SwiftUI

/// A podcast's own settings, on its screen: where new episodes go, its speed, its intro skip.
struct ShowSettingsCard: View {
    let podcastID: String

    @Environment(ShowSettingsStore.self) private var shows

    private static let introChoices: [Double] = [0, 15, 30, 45, 60, 90, 120]

    var body: some View {
        let settings = shows.settings(for: podcastID)
        VStack(alignment: .leading, spacing: 10) {
            Text("New episodes go to")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondary)
            Picker("New episodes go to", selection: Binding(get: { settings.route }, set: { route in shows.update(podcastID) { $0.route = route } })) {
                Text("Inbox").tag(ShowSettings.Route.inbox)
                Text("Queue").tag(ShowSettings.Route.queue)
                Text("Archive").tag(ShowSettings.Route.archive)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(help(settings.route))
                .font(.footnote)
                .foregroundStyle(Theme.secondary)

            Divider().overlay(Theme.hairline)
            row("Playback speed") {
                Picker("Playback speed", selection: Binding(get: { settings.speed }, set: { speed in shows.update(podcastID) { $0.speed = speed } })) {
                    Text("Default").tag(Float?.none)
                    ForEach(Player.speeds.sorted(), id: \.self) { speed in
                        Text(Format.rate(speed)).tag(Float?.some(speed))
                    }
                }
            }
            Divider().overlay(Theme.hairline)
            row("Skip intro") {
                Picker("Skip intro", selection: Binding(get: { settings.skipIntro }, set: { seconds in shows.update(podcastID) { $0.skipIntro = seconds } })) {
                    ForEach(Self.introChoices, id: \.self) { seconds in
                        Text(seconds == 0 ? "Off" : "\(Int(seconds)) s").tag(seconds)
                    }
                }
            }
        }
        .padding(14)
        .background(Theme.surface, in: .rect(cornerRadius: 16))
    }

    private func row<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack {
            Text(label).font(.subheadline)
            Spacer()
            control()
                .labelsHidden()
                .pickerStyle(.menu)
        }
        .frame(minHeight: 44)
    }

    private func help(_ route: ShowSettings.Route) -> String {
        switch route {
        case .inbox: "New episodes wait in the Inbox until you queue or archive them."
        case .queue: "New episodes skip the Inbox and go to the end of your Queue."
        case .archive: "New episodes are archived. Find them here whenever you want one."
        }
    }
}

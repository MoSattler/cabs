import SwiftUI

/// Listening preferences, kept in UserDefaults (this device, all accounts).
enum Preferences {
    static let skipBackKey = "skipBackSeconds"
    static let skipForwardKey = "skipForwardSeconds"
    static let defaultRateKey = "defaultRate"
    static let removeFinishedDownloadsKey = "removeFinishedDownloads"

    /// Lengths with a matching SF Symbol (gobackward.N / goforward.N).
    static let skipChoices: [Double] = [10, 15, 30, 45, 60]

    static var skipBack: Double { double(skipBackKey) ?? 15 }
    static var skipForward: Double { double(skipForwardKey) ?? 30 }
    static var defaultRate: Float { Float(double(defaultRateKey) ?? 1) }
    static var removeFinishedDownloads: Bool { UserDefaults.standard.bool(forKey: removeFinishedDownloadsKey) }

    private static func double(_ key: String) -> Double? {
        UserDefaults.standard.object(forKey: key) as? Double
    }
}

/// Settings, from the server button on the Library tab: account, playback, downloads.
struct SettingsSheet: View {
    let app: AppModel
    let client: APIClient

    @Environment(\.dismiss) private var dismiss
    @Environment(Player.self) private var player
    @State private var isSigningOut = false
    @AppStorage(Preferences.skipBackKey) private var skipBack = 15.0
    @AppStorage(Preferences.skipForwardKey) private var skipForward = 30.0
    @AppStorage(Preferences.defaultRateKey) private var defaultRate = 1.0
    @AppStorage(Preferences.removeFinishedDownloadsKey) private var removeFinishedDownloads = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Text("Settings").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { dismiss() }
                        .font(.callout.weight(.semibold))
                        .frame(minHeight: 44)
                }

                group("Account") {
                    row("Server") { Text(client.serverURL.absoluteString).lineLimit(1).truncationMode(.middle) }
                    Divider().overlay(Theme.hairline)
                    row("Signed in as") { Text(client.username) }
                }

                group("Playback") {
                    row("Skip back") { seconds($skipBack) }
                    Divider().overlay(Theme.hairline)
                    row("Skip forward") { seconds($skipForward) }
                    Divider().overlay(Theme.hairline)
                    row("Default speed") {
                        Picker("Default speed", selection: $defaultRate) {
                            ForEach(Player.speeds.sorted(), id: \.self) { rate in
                                Text(Format.rate(rate)).tag(Double(rate))
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Remove downloads when finished", isOn: $removeFinishedDownloads)
                        .font(.subheadline)
                        .tint(Theme.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 52)
                        .background(Theme.surface, in: .rect(cornerRadius: 14))
                    DownloadsSection()
                }

                Button(role: .destructive) {
                    isSigningOut = true
                    Task {
                        await player.stop() // saves the position while the session is still valid
                        await app.signOut()
                    }
                } label: {
                    Text("Sign out")
                        .font(.callout.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(Theme.raised, in: .rect(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                .disabled(isSigningOut)
            }
            .padding(20)
        }
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .presentationDetents([.large])
        .preferredColorScheme(.dark)
    }

    private func seconds(_ value: Binding<Double>) -> some View {
        Picker("Seconds", selection: value) {
            ForEach(Preferences.skipChoices, id: \.self) { Text("\(Int($0)) s").tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0, content: content)
                .padding(.horizontal, 14)
                .background(Theme.surface, in: .rect(cornerRadius: 14))
        }
    }

    private func row<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.secondary)
            Spacer()
            value()
        }
        .font(.subheadline)
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }
}

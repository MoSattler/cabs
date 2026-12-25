import SwiftUI

/// Preferences, kept in UserDefaults (this device, all accounts).
enum Preferences {
    static let skipBackKey = "skipBackSeconds"
    static let skipForwardKey = "skipForwardSeconds"
    static let defaultRateKey = "defaultRate"
    /// Read and written by `DownloadManager.overCellular`.
    static let downloadOverCellularKey = "downloadOverCellular"
    /// The Mac's menu bar player.
    static let showsInMenuBarKey = "showsInMenuBar"

    /// Lengths with a matching SF Symbol (gobackward.N / goforward.N).
    static let skipChoices: [Double] = [10, 15, 30, 45, 60]

    static var skipBack: Double { double(skipBackKey) ?? 15 }
    static var skipForward: Double { double(skipForwardKey) ?? 30 }
    static var defaultRate: Float { Float(double(defaultRateKey) ?? 1) }

    private static func double(_ key: String) -> Double? {
        UserDefaults.standard.object(forKey: key) as? Double
    }
}

/// Which Cabs this is, and where to find out more about it.
enum About {
    static let website = URL(string: "https://mosattler.github.io/cabs/")!
    static let support = URL(string: "https://mosattler.github.io/cabs/support/")!
    static let privacy = URL(string: "https://mosattler.github.io/cabs/privacy/")!
    static let source = URL(string: "https://github.com/MoSattler/cabs")!

    /// "0.2.0 (5)": the version and build from the app's Info.plist, as TestFlight shows them.
    /// Read from the bundle, not the project, since App Store Connect may raise the build
    /// number when a release is uploaded.
    static func version(_ info: [String: Any]? = Bundle.main.infoDictionary) -> String? {
        guard let version = info?["CFBundleShortVersionString"] as? String else { return nil }
        guard let build = info?["CFBundleVersion"] as? String else { return version }
        return "\(version) (\(build))"
    }
}

/// Settings, from the server button on the Library tab: account, playback, downloads, about.
struct SettingsSheet: View {
    let app: AppModel
    let client: APIClient

    @Environment(\.dismiss) private var dismiss
    @Environment(Player.self) private var player
    @State private var isSigningOut = false
    @AppStorage(Preferences.skipBackKey) private var skipBack = 15.0
    @AppStorage(Preferences.skipForwardKey) private var skipForward = 30.0
    @AppStorage(Preferences.defaultRateKey) private var defaultRate = 1.0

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

                DownloadsSection()

                group("About") {
                    if let version = About.version() {
                        row("Version") { Text(version).monospacedDigit() }
                        Divider().overlay(Theme.hairline)
                    }
                    link("Website", About.website)
                    Divider().overlay(Theme.hairline)
                    link("Support", About.support)
                    Divider().overlay(Theme.hairline)
                    ShareLink(item: DiagnosticLog(), preview: SharePreview("Cabs log")) {
                        action("Share diagnostic log", systemImage: "square.and.arrow.up")
                    }
                    .foregroundStyle(Theme.text)
                    Divider().overlay(Theme.hairline)
                    link("Privacy policy", About.privacy)
                    Divider().overlay(Theme.hairline)
                    link("Source code on GitHub", About.source)
                }

                Button(role: .destructive) {
                    isSigningOut = true
                    Task { await app.signOut() }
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

    private func link(_ label: String, _ destination: URL) -> some View {
        Link(destination: destination) { action(label, systemImage: "arrow.up.right") }
            .foregroundStyle(Theme.text)
    }

    /// A tappable row: its label, and a symbol at the end saying what the tap does.
    private func action(_ label: String, systemImage: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.tertiary)
                .accessibilityHidden(true)
        }
        .font(.subheadline)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }
}

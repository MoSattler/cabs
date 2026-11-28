import SwiftUI

/// Colours from the design canvas. The app is dark-only.
public enum Theme {
    static let background = Color(hex: 0x0D0E11)
    static let surface = Color(hex: 0x17191E)
    static let raised = Color(hex: 0x1F2228)
    static let hairline = Color(hex: 0x2A2D34)
    static let text = Color(hex: 0xF2F1EE)
    static let secondary = Color(hex: 0xA3A6AD)
    static let tertiary = Color(hex: 0x858993)
    public static let accent = Color(hex: 0xF4A72A)
    static let onAccent = Color(hex: 0x1A1203)
    static let positive = Color(hex: 0x7BD389)
    /// The Inbox's blue, after Castro's.
    static let inbox = Color(hex: 0x3D7BD9)

    /// The Queue's symbol, after Castro's: what plays, on top of what comes after it.
    static let queueSymbol = "play.square.stack"
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

enum FieldKind {
    case url, username, password, search
}

extension View {
    /// Keyboard and autofill traits for text fields. iOS only; a no-op where those modifiers don't exist.
    @ViewBuilder
    func fieldTraits(_ kind: FieldKind) -> some View {
        #if os(iOS)
        switch kind {
        case .url:
            keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
        case .username:
            textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
        case .password:
            textContentType(.password)
        case .search:
            textInputAutocapitalization(.never).autocorrectionDisabled()
        }
        #else
        self
        #endif
    }

    /// Pushed screens: small centred title, back button.
    @ViewBuilder
    func inlineNavigationTitle(_ title: String) -> some View {
        #if os(iOS)
        navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        #else
        navigationTitle(title)
        #endif
    }

}

/// Filled accent button from the design (Sign in, Resume, Play).
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.bold))
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(Theme.onAccent)
            .background(Theme.accent.opacity(isEnabled ? 1 : 0.4), in: .rect(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

import SwiftUI

/// "Connect to server" from the design: server address first, then username and password.
struct ConnectView: View {
    @State private var model: ConnectModel
    @FocusState private var focus: Field?

    private enum Field { case address, username, password }

    init(app: AppModel, notice: String?) {
        _model = State(initialValue: ConnectModel(app: app, notice: notice))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                header
                VStack(alignment: .leading, spacing: 16) {
                    serverField
                    if model.server != nil {
                        credentialFields
                    }
                    if let message = model.errorMessage {
                        Text(message)
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.accent)
                    }
                    actionButton
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 48)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            Text("Cabs talks only to your own server. Your sign-in stays in the Keychain.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .padding(.bottom, 8)
        }
        .background(Theme.background)
        .animation(.default, value: model.server)
        .onAppear { focus = .address }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "text.line.first.and.arrowtriangle.forward")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Theme.onAccent)
                .frame(width: 64, height: 64)
                .background(Theme.accent, in: .rect(cornerRadius: 16))
                .accessibilityHidden(true)
            Text("Cabs")
                .font(.system(size: 40, weight: .semibold, design: .serif))
                .padding(.top, 8)
            Text("Your Audiobookshelf books and podcasts, in one queue.")
                .font(.system(size: 16))
                .foregroundStyle(Theme.secondary)
        }
    }

    private var serverField: some View {
        VStack(alignment: .leading, spacing: 6) {
            fieldLabel("Server address")
            HStack(spacing: 8) {
                TextField("https://abs.example.com", text: $model.address)
                    .fieldTraits(.url)
                    .focused($focus, equals: .address)
                    .submitLabel(.continue)
                    .onSubmit { Task { await model.checkServer() } }
                    .accessibilityLabel("Server address")
                if model.server != nil {
                    Label("Found", systemImage: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.positive)
                }
            }
            .modifier(FieldBox())
            if model.isInsecure {
                Text("This address uses http, so your password is sent unencrypted.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.accent)
            }
        }
    }

    private var credentialFields: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                fieldLabel("Username")
                TextField("Username", text: $model.username)
                    .fieldTraits(.username)
                    .focused($focus, equals: .username)
                    .submitLabel(.next)
                    .onSubmit { focus = .password }
                    .accessibilityLabel("Username")
                    .modifier(FieldBox())
            }
            VStack(alignment: .leading, spacing: 6) {
                fieldLabel("Password")
                SecureField("Password", text: $model.password)
                    .fieldTraits(.password)
                    .focused($focus, equals: .password)
                    .submitLabel(.go)
                    .onSubmit { Task { await model.signIn() } }
                    .accessibilityLabel("Password")
                    .modifier(FieldBox())
            }
        }
        .onAppear { focus = .username }
    }

    @ViewBuilder
    private var actionButton: some View {
        if model.server == nil {
            Button {
                Task { await model.checkServer() }
            } label: {
                buttonLabel("Continue")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!model.canCheckServer)
        } else {
            Button {
                Task { await model.signIn() }
            } label: {
                buttonLabel("Sign in")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!model.canSignIn)
        }
    }

    private func buttonLabel(_ title: String) -> some View {
        HStack(spacing: 10) {
            if model.isWorking {
                ProgressView().tint(Theme.onAccent)
            }
            Text(title)
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.secondary)
            .accessibilityHidden(true)
    }
}

private struct FieldBox: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 16))
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background(Theme.surface, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline))
    }
}

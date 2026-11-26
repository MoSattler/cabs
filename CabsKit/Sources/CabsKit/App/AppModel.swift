import Foundation
import Observation

/// Whether someone is signed in, and the client for their session.
@MainActor
@Observable
public final class AppModel {
    public enum Phase {
        case restoring
        case signedOut(notice: String?)
        case signedIn(APIClient)
    }

    public private(set) var phase: Phase = .restoring

    private let store: any CredentialStore
    private let transport: HTTPTransport

    public init(store: any CredentialStore, transport: @escaping HTTPTransport = URLSession.shared.transport) {
        self.store = store
        self.transport = transport
    }

    public var auth: AuthService { AuthService(transport: transport) }

    /// Picks up a saved session. Shows the app right away (it must work offline) and checks the
    /// session in the background; an expired session signs out through `onSessionExpired`.
    public func restore() async {
        guard let saved = store.load() else {
            phase = .signedOut(notice: nil)
            return
        }
        let client = makeClient(saved)
        phase = .signedIn(client)
        try? await client.authorize()
    }

    public func didSignIn(_ credentials: Credentials) throws {
        try store.save(credentials)
        phase = .signedIn(makeClient(credentials))
    }

    public func signOut() async {
        if case .signedIn(let client) = phase {
            await client.logout()
        }
        store.clear()
        phase = .signedOut(notice: nil)
    }

    private func makeClient(_ credentials: Credentials) -> APIClient {
        let sessionID = UUID()
        let client = APIClient(credentials: credentials, store: store, transport: transport) { [weak self] in
            Task { @MainActor in self?.sessionExpired(sessionID) }
        }
        currentSessionID = sessionID
        return client
    }

    private var currentSessionID: UUID?

    private func sessionExpired(_ sessionID: UUID) {
        // Ignore a late report from a session that was already replaced or signed out.
        guard sessionID == currentSessionID, case .signedIn = phase else { return }
        currentSessionID = nil
        phase = .signedOut(notice: CabsError.sessionExpired.errorDescription)
    }
}

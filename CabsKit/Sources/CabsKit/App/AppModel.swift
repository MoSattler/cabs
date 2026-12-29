import Foundation
import Observation

/// Whether someone is signed in, and their session.
@MainActor
@Observable
public final class AppModel {
    public enum Phase {
        case restoring
        case signedOut(notice: String?)
        case signedIn(Session)
    }

    public private(set) var phase: Phase = .restoring

    private let store: any CredentialStore
    private let storage: Session.Storage
    private let transport: HTTPTransport

    public init(store: any CredentialStore, storage: Session.Storage, transport: @escaping HTTPTransport = URLSession.shared.transport) {
        self.store = store
        self.storage = storage
        self.transport = transport
    }

    public var auth: AuthService { AuthService(transport: transport) }

    /// Picks up a saved session; does nothing once that has been done. Shows the app right away
    /// (it must work offline) and checks the session in the background; an expired session
    /// signs out through `sessionExpired`.
    public func restore() async {
        guard case .restoring = phase else { return }
        guard let saved = store.load() else {
            phase = .signedOut(notice: nil)
            return
        }
        let session = makeSession(saved)
        phase = .signedIn(session)
        try? await session.client.authorize()
    }

    public func didSignIn(_ credentials: Credentials) throws {
        try store.save(credentials)
        phase = .signedIn(makeSession(credentials))
    }

    public func signOut() async {
        if case .signedIn(let session) = phase {
            await session.end() // saves the position while the tokens still work
            await session.client.logout()
        }
        store.clear()
        phase = .signedOut(notice: nil)
    }

    /// Stops playback and tells the server where, and what was changed in the Queue, before the Mac
    /// app quits.
    public func stopPlayback() async {
        guard case .signedIn(let session) = phase else { return }
        await session.player.stop()
        await session.sendQueue()
    }

    private func makeSession(_ credentials: Credentials) -> Session {
        let sessionID = UUID()
        let client = APIClient(credentials: credentials, store: store, transport: transport) { [weak self] in
            Task { @MainActor in self?.sessionExpired(sessionID) }
        }
        currentSessionID = sessionID
        return Session(client: client, storage: storage)
    }

    private var currentSessionID: UUID?

    private func sessionExpired(_ sessionID: UUID) {
        // Ignore a late report from a session that was already replaced or signed out.
        guard sessionID == currentSessionID, case .signedIn(let session) = phase else { return }
        currentSessionID = nil
        phase = .signedOut(notice: CabsError.sessionExpired.errorDescription)
        Task { await session.end() }
    }
}

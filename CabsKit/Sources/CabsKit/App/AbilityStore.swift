import Foundation
import Observation

/// What the server last said this account may do: what it would refuse isn't shown. Kept on the
/// device, one file per account, so the app has its shape from the start and offline.
@MainActor
@Observable
final class AbilityStore {
    private(set) var abilities = APIClient.Abilities()
    private let fileURL: URL?

    /// `fileURL` nil keeps them in memory only (tests, previews).
    init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL), let stored = try? JSONDecoder().decode(APIClient.Abilities.self, from: data) {
            abilities = stored
        }
    }

    func refresh(client: APIClient) async {
        guard let latest = try? await client.abilities(), latest != abilities else { return }
        abilities = latest
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(latest).write(to: fileURL, options: .atomic)
        } catch {
            // Right for this launch; the next change tries again.
        }
    }
}

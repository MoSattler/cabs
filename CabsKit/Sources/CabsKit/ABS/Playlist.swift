import Foundation

/// A playlist and what is in it, in order ("Playlist Expanded"). It belongs to one library and
/// holds either books or episodes. Only the account that made it sees it.
struct Playlist: Decodable, Sendable {
    struct Item: Decodable, Sendable {
        /// Books come with their chapters and files, podcasts without their episodes.
        let libraryItem: LibraryItem
        let episode: Episode?

        var key: ProgressKey { ProgressKey(itemID: libraryItem.id, episodeID: episode?.id) }
    }

    let id: String
    let libraryId: String
    let name: String
    let description: String?
    /// Milliseconds since 1970.
    let createdAt: Double
    let items: [Item]
}

extension APIClient {
    /// The account's playlists in a library, each with everything in it ("Get a Library's User
    /// Playlists").
    func playlists(in libraryID: String) async throws -> [Playlist] {
        struct Payload: Decodable { let results: [Playlist] }
        return try await send("api/libraries/\(libraryID)/playlists").decode(Payload.self).results
    }

    /// One playlist, nil once it is gone ("Get a Playlist").
    func playlist(_ id: String) async throws -> Playlist? {
        do {
            return try await send("api/playlists/\(id)").decode(Playlist.self)
        } catch CabsError.server(status: 404, _) {
            return nil
        }
    }

    /// "Create a Playlist".
    func createPlaylist(in libraryID: String, name: String, description: String, of keys: [ProgressKey]) async throws -> Playlist {
        struct Body: Encodable {
            let libraryId: String
            let name: String
            let description: String
            let items: [PlaylistEntry]
        }
        let body = Body(libraryId: libraryID, name: name, description: description, items: keys.map(PlaylistEntry.init))
        return try await send("api/playlists", method: "POST", json: body).decode(Playlist.self)
    }

    /// Puts a book or an episode at the end ("Add an Item to a Playlist"). The server refuses one
    /// that is in it already, and one it no longer has.
    func add(_ key: ProgressKey, toPlaylist id: String) async throws -> Playlist {
        try await send("api/playlists/\(id)/item", method: "POST", json: PlaylistEntry(key)).decode(Playlist.self)
    }

    /// Takes a book or an episode out. The playlist goes with its last one ("Remove an Item From a
    /// Playlist").
    func remove(_ key: ProgressKey, fromPlaylist id: String) async throws -> Playlist {
        let path = ["api/playlists", id, "item", key.itemID, key.episodeID].compactMap(\.self).joined(separator: "/")
        return try await send(path, method: "DELETE").decode(Playlist.self)
    }

    /// Puts what is in a playlist in the order of `keys`, and changes its description ("Update a
    /// Playlist"). The server only reorders: it refuses `keys` if there are more or fewer of them.
    func arrangePlaylist(_ id: String, as keys: [ProgressKey], description: String) async throws -> Playlist {
        struct Body: Encodable {
            let description: String
            let items: [PlaylistEntry]
        }
        let body = Body(description: description, items: keys.map(PlaylistEntry.init))
        return try await send("api/playlists/\(id)", method: "PATCH", json: body).decode(Playlist.self)
    }
}

/// "Playlist Item".
private struct PlaylistEntry: Encodable {
    let libraryItemId: String
    let episodeId: String?

    init(_ key: ProgressKey) {
        libraryItemId = key.itemID
        episodeId = key.episodeID
    }
}

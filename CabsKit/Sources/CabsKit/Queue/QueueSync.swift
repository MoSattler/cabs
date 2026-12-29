import Foundation

/// The Queue as the server has it, so that every device of an account has the same one. A playlist
/// belongs to one library and holds either books or episodes, so every library with something in
/// the Queue has its own. The description, a playlist's only free field, says which places its
/// entries have in the whole Queue: "1, 2, 4", and the 3 is in another library's.
struct ServerQueue: Sendable {
    static let name = "Cabs Queue"
    private static let label = "Places in the Cabs Queue:"

    /// In the server's order. A library has more than one playlist, the oldest first, only after two
    /// devices made one at the same moment.
    let libraries: [(id: String, playlists: [Playlist])]

    private var playlists: [Playlist] { libraries.flatMap(\.playlists) }

    /// Cabs numbers the whole Queue 1, 2, 3 and so on. When that isn't what the playlists say
    /// together, another device is writing at this moment, or they were changed outside Cabs.
    var addsUp: Bool {
        let told = playlists.map { Self.places(in: $0.description) ?? [] }, places = told.flatMap(\.self).sorted()
        return zip(told, playlists).allSatisfy { $0.count == $1.items.count } && places == Array(1..<places.count + 1)
    }

    /// The whole Queue, put together by the places. What was put in outside Cabs has none and goes
    /// to the end. Where something was taken out outside Cabs, nobody can tell which place that was:
    /// the entries then share the places they have in `last`, this device's last copy of the Queue.
    func keys(last: [ProgressKey]) -> [ProgressKey] {
        var placed: [(Int, ProgressKey)] = []
        for playlist in playlists {
            let keys = playlist.items.map(\.key)
            var places: [Int?]
            if let told = Self.places(in: playlist.description), told.count <= keys.count {
                places = told + Array(repeating: nil, count: keys.count - told.count)
            } else {
                var known = keys.compactMap(last.firstIndex).sorted().map { $0 + 1 }[...]
                places = keys.map { last.contains($0) ? known.popFirst() : nil }
            }
            // One without a place goes right before the next that has one, or to the end.
            for index in places.indices.reversed() { places[index] = places[index] ?? places[(index + 1)...].first ?? .max }
            placed += zip(places.compactMap(\.self), keys)
        }
        var seen: Set<ProgressKey> = []
        return placed.sorted { $0.0 < $1.0 }.map(\.1).filter { seen.insert($0).inserted }
    }

    /// What belongs in a library's playlist when this is the Queue, and the description with it.
    static func part(of entries: [MediaEntry], in libraryID: String) -> (keys: [ProgressKey], description: String) {
        let part = entries.enumerated().filter { $0.element.item.libraryId == libraryID }
        return (part.map(\.element.id), "\(label) \(part.map { String($0.offset + 1) }.joined(separator: ", "))")
    }

    static func isPart(_ playlist: Playlist) -> Bool {
        playlist.name == name || playlist.description?.hasPrefix(label) == true
    }

    /// nil if there is something else in the description, or numbers that don't rise.
    private static func places(in description: String?) -> [Int]? {
        guard let description, description.hasPrefix(label) else { return nil }
        let numbers = description.dropFirst(label.count).split(separator: ",", omittingEmptySubsequences: false)
        let places = numbers.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        return places.count == numbers.count && zip(places, places.dropFirst()).allSatisfy(<) ? places : nil
    }
}

// MARK: Reading and writing

extension ServerQueue {
    /// `known` has the playlists by library. Where it has none, or one that is gone, the library is
    /// asked for all of the person's playlists, which come with everything in them.
    init(from client: APIClient, known: [String: String]) async throws {
        var libraries: [(id: String, playlists: [Playlist])] = []
        for library in try await client.libraries() {
            if let id = known[library.id], let playlist = try await client.playlist(id) {
                libraries.append((library.id, [playlist]))
            } else {
                let parts = try await client.playlists(in: library.id).filter(Self.isPart)
                libraries.append((library.id, parts.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }))
            }
        }
        self.libraries = libraries
    }

    /// To ask for by its id from now on: the playlist of each library that has only one. A second
    /// one can only be found in the library's list.
    var known: [String: String] {
        Dictionary(uniqueKeysWithValues: libraries.compactMap { $0.playlists.count == 1 ? ($0.id, $0.playlists[0].id) : nil })
    }

    func contains(_ key: ProgressKey) -> Bool {
        playlists.contains { $0.items.contains { $0.key == key } }
    }

    /// Everything in the Queue as the server has it now.
    var details: [ProgressKey: MediaDetails] {
        let details = playlists.flatMap(\.items).map { ($0.key, MediaDetails(item: $0.libraryItem, episode: $0.episode)) }
        return Dictionary(details, uniquingKeysWith: { first, _ in first })
    }

    /// Makes `entries` the Queue on the server. They come from what was read here, and only that is
    /// changed: what isn't in it was put in by another device since. False if everything has to be
    /// read again: the server refused something, another device has written too, or a playlist is
    /// new, and another device may have made one at the same moment.
    func write(_ entries: [MediaEntry], with client: APIClient) async throws -> Bool {
        var isWritten = true
        for (library, playlists) in libraries {
            let (keys, description) = Self.part(of: entries, in: library)
            do {
                if let playlist = playlists.first {
                    try await write(keys, description, to: playlist, with: client)
                    for spare in playlists.dropFirst() { try await empty(spare, with: client) }
                } else if !keys.isEmpty {
                    _ = try await client.createPlaylist(in: library, name: Self.name, description: description, of: keys)
                    isWritten = false
                }
            } catch CabsError.server(status: 400, _), CabsError.server(status: 404, _), is Changed {
                isWritten = false
            }
        }
        return isWritten
    }

    /// Something was put in or taken out of a playlist since it was read.
    private struct Changed: Error {}

    /// Puts in what is missing before it takes anything out: the server deletes a playlist along
    /// with its last entry.
    private func write(_ keys: [ProgressKey], _ description: String, to playlist: Playlist, with client: APIClient) async throws {
        let read = playlist.items.map(\.key)
        var there = read
        for key in keys where !read.contains(key) { there = try await client.add(key, toPlaylist: playlist.id).items.map(\.key) }
        for key in read where !keys.contains(key) { there = try await client.remove(key, fromPlaylist: playlist.id).items.map(\.key) }
        if Set(there) == Set(keys), !keys.isEmpty, there != keys || playlist.description != description {
            there = try await client.arrangePlaylist(playlist.id, as: keys, description: description).items.map(\.key)
        }
        guard there == keys else { throw Changed() }
    }

    /// What is in a second playlist has been put in the first. Deleting it as a whole would lose what
    /// another device has just put in.
    private func empty(_ spare: Playlist, with client: APIClient) async throws {
        var left = spare.items.count
        for item in spare.items { left = try await client.remove(item.key, fromPlaylist: spare.id).items.count }
        guard left == 0 else { throw Changed() }
    }
}

// MARK: Merging

extension [ProgressKey] {
    /// What was changed in this Queue since `last`, done to `server`, the Queue as the server has it
    /// by now. `last` is this device's last copy of that one; without any, before the first sync,
    /// what only this device has goes to the end. `playing` plays here, so it comes first, whatever
    /// was done elsewhere.
    func rebased(from last: [ProgressKey]?, onto server: [ProgressKey], playing: ProgressKey?) -> [ProgressKey] {
        var server = server
        if let playing, contains(playing) { server = [playing] + server.filter { $0 != playing } }
        guard let last else { return server + filter { !server.contains($0) } }
        var takenOut: Set<ProgressKey> = [], putIn: Set<ProgressKey> = [] // in both: moved
        for change in difference(from: last) {
            switch change {
            case .remove(_, let key, _): takenOut.insert(key)
            case .insert(_, let key, _): putIn.insert(key)
            }
        }
        // Added here, it goes to its place here, though the server may have it already: the connection
        // can be lost after it was added there, before it was put in its place.
        var result = server.filter { !takenOut.contains($0) && !putIn.contains($0) }
        for (index, key) in enumerated() where putIn.contains(key) {
            if takenOut.contains(key), !server.contains(key) { continue } // moved here, taken off there: it stays off
            let above = self[..<index].last(where: result.contains).flatMap(result.firstIndex)
            result.insert(key, at: above.map { $0 + 1 } ?? 0)
        }
        return result
    }
}

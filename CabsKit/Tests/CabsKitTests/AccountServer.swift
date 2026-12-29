import Foundation
import os
@testable import CabsKit

/// Stands in for the server and keeps one account's progress and playlists on it, by the rules read
/// in Audiobookshelf 2.38.0 (`syncSession`, `closeSession`, `syncLocalSession`,
/// `MediaProgress.applyProgressUpdate`, `PlaylistController`).
/// Every item is a minute long.
final class AccountServer: Sendable {
    struct Record {
        var time = 0.0
        var isFinished = false
        /// Taken off Continue Listening.
        var isHidden = false
        /// When it last changed: by the server's clock, or, from a session recorded on a device,
        /// by the device's.
        var lastUpdate = 0.0
    }

    struct SavedPlaylist {
        let id: String
        let library: String
        let createdAt: Double
        var name: String
        var description: String?
        var keys: [ProgressKey]
    }

    private let records = OSAllocatedUnfairLock(initialState: [ProgressKey: Record]())
    let playlists = OSAllocatedUnfairLock(initialState: [SavedPlaylist]())
    private let content = OSAllocatedUnfairLock(initialState: Fixture.entries)
    private let libraries = Fixture.entries.map(\.item.libraryId).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    /// The server's clock, in milliseconds. It moves on by one with each change, so it is behind
    /// the devices' clocks.
    private let clock = OSAllocatedUnfairLock(initialState: Date().timeIntervalSince1970 * 1000)
    /// While set, requests whose path ends in it get no answer. "" is all of them.
    let silence = OSAllocatedUnfairLock<String?>(initialState: nil)
    /// Since it was restarted, it knows none of the sessions it opened before.
    let isRestarted = OSAllocatedUnfairLock(initialState: false)

    /// With the connection gone, the server doesn't get a request, or the device not its answer.
    enum Loss { case request, answer }

    subscript(_ item: LibraryItem) -> Record? { self[ProgressKey(itemID: item.id)] }
    subscript(_ key: ProgressKey) -> Record? { records.withLock { $0[key] } }

    func change(_ id: String, at date: Double? = nil, _ change: @Sendable (inout Record) -> Void) {
        self.change(ProgressKey(itemID: id), at: date, change)
    }

    func change(_ key: ProgressKey, at date: Double? = nil, _ change: @Sendable (inout Record) -> Void) {
        let now = tick()
        records.withLock { records in
            change(&records[key, default: Record()])
            records[key]?.lastUpdate = date ?? now
        }
    }

    /// Takes something off the server.
    func lose(_ key: ProgressKey) {
        content.withLock { $0.removeAll { $0.id == key } }
        records.withLock { $0[key] = nil }
        playlists.withLock { playlists in
            for index in playlists.indices { playlists[index].keys.removeAll { $0 == key } }
            playlists.removeAll(where: \.keys.isEmpty)
        }
    }

    private func tick() -> Double { clock.withLock { $0 += 1; return $0 } }

    private func progressID(_ key: ProgressKey) -> String { ["progress", key.itemID, key.episodeID].compactMap(\.self).joined(separator: "-") }

    private func json(_ key: ProgressKey, _ record: Record) -> [String: Any] {
        [
            "id": progressID(key), "libraryItemId": key.itemID, "episodeId": key.episodeID ?? NSNull(), "duration": 60, "progress": record.time / 60,
            "currentTime": record.time, "isFinished": record.isFinished, "hideFromContinueListening": record.isHidden, "lastUpdate": record.lastUpdate,
        ]
    }

    /// `date` comes with a session recorded on a device; what changed later than that stays.
    private func reach(_ time: Double, in key: ProgressKey, at date: Double? = nil) {
        let record = self[key]
        guard record?.time != time, date.map({ $0 >= record?.lastUpdate ?? 0 }) ?? true else { return }
        change(key, at: date) { $0.time = time; $0.isFinished = 60 - time < 10; $0.isHidden = false }
    }

    /// `loses` is asked right before the server gets a request, so it can also do something then.
    func stub(loses: @escaping @Sendable (URLRequest) async -> Loss? = { _ in nil }) -> StubServer {
        StubServer { [self] request in
            while let end = silence.withLock({ $0 }), request.url?.path().hasSuffix(end) == true { try await Task.sleep(for: .milliseconds(10)) }
            let loss = await loses(request)
            if loss == .request { throw URLError(.networkConnectionLost) }
            let answer = try answer(request)
            if loss == .answer { throw URLError(.networkConnectionLost) }
            return answer
        }
    }

    private func answer(_ request: URLRequest) throws -> (Int, Data) {
        let path = Array((request.url?.pathComponents ?? []).dropFirst(2)), body = request.jsonBody, method = request.httpMethod ?? "GET"
        let all = records.withLock { $0 }, content = content.withLock { $0 }
        switch (method, path.first, path.last) {
        case (_, "me", "me"):
            return (200, StubServer.json(["mediaProgress": all.map { json($0.key, $0.value) }]))
        case (_, "me", "items-in-progress"):
            let started = content.filter { all[$0.id].map { !$0.isFinished && $0.time > 0 } == true }.map { entry in
                let item = entry.item
                return LibraryItem(id: item.id, libraryId: item.libraryId, mediaType: item.mediaType, addedAt: item.addedAt, updatedAt: item.updatedAt, media: item.media, recentEpisode: entry.episode)
            }
            return (200, try JSONEncoder().encode(["libraryItems": started]))
        case (_, "me", "remove-from-continue-listening"):
            guard let key = all.keys.first(where: { progressID($0) == path[2] }) else { return (404, Data()) }
            change(key) { $0.isHidden = true }
            return (200, Data())
        case ("PATCH", "me", _):
            let isFinished = body?["isFinished"] as? Bool, isHidden = body?["hideFromContinueListening"] as? Bool
            change(Self.key(path[2...])) {
                if isFinished == false, $0.isFinished { $0.time = 0 }
                $0.isFinished = isFinished ?? $0.isFinished
                $0.isHidden = isHidden ?? $0.isHidden
            }
            return (200, Data())
        case ("GET", "me", _):
            let key = Self.key(path[2...])
            return all[key].map { (200, StubServer.json(json(key, $0))) } ?? (404, Data())
        case (_, "authorize", _):
            return (200, StubServer.json(["user": ["type": "user", "permissions": ["download": false, "update": false, "delete": false]]]))
        case (_, "items", "play"):
            let record = all[ProgressKey(itemID: path[1])] ?? Record()
            return (200, StubServer.json([
                "id": path[1], "libraryItemId": path[1], "displayTitle": "A book", "duration": 60, "currentTime": record.isFinished ? 0 : record.time,
                "chapters": [], "audioTracks": [["index": 1, "startOffset": 0, "duration": 60]], "playMethod": 0,
            ] as [String: Any]))
        case ("GET", "items", let id?):
            return try content.first { $0.item.id == id }.map { (200, try JSONEncoder().encode($0.item)) } ?? (404, Data())
        case ("GET", "podcasts", let id?):
            return try content.first { $0.episode?.id == id }.map { (200, try JSONEncoder().encode($0.episode)) } ?? (404, Data())
        case (_, "session", let last):
            let isLocal = last == "local"
            guard isLocal || !isRestarted.withLock({ $0 }) else { return (404, Data()) }
            let key = isLocal ? Self.key(body) : ProgressKey(itemID: path[1])
            if let key, let time = body?["currentTime"] as? Double { reach(time, in: key, at: body?["updatedAt"] as? Double) }
            return (200, Data())
        case (_, "libraries", "libraries"):
            return (200, StubServer.json(["libraries": libraries.map { id in
                ["id": id, "name": id, "mediaType": id == Fixture.entries.last?.item.libraryId ? "podcast" : "book"]
            }]))
        case (_, "libraries", "items"):
            let items = Dictionary(content.filter { $0.item.libraryId == path[1] }.map { ($0.item.id, $0.item) }, uniquingKeysWith: { first, _ in first })
            struct Page: Encodable { let results: [LibraryItem], total: Int }
            return (200, try JSONEncoder().encode(Page(results: Array(items.values), total: items.count)))
        case (_, "libraries", "playlists"):
            return (200, try JSONEncoder().encode(["results": playlists.withLock { $0 }.filter { $0.library == path[1] }.map { PlaylistAnswer($0, content) }]))
        case (_, "playlists", _):
            return try answer(method, path, body, content)
        default:
            return (200, Data())
        }
    }

    // MARK: Playlists

    private struct PlaylistAnswer: Encodable {
        struct Item: Encodable {
            let libraryItem: LibraryItem
            let episode: Episode?
        }

        let id, libraryId, name: String
        let description: String?
        let createdAt: Double
        let items: [Item]

        init(_ playlist: SavedPlaylist, _ content: [MediaEntry]) {
            (id, libraryId, name, description, createdAt) = (playlist.id, playlist.library, playlist.name, playlist.description, playlist.createdAt)
            items = playlist.keys.compactMap { key in content.first { $0.id == key }.map { Item(libraryItem: $0.item, episode: $0.episode) } }
        }
    }

    private static func key(_ path: ArraySlice<String>) -> ProgressKey {
        ProgressKey(itemID: path.first ?? "", episodeID: path.dropFirst().first)
    }

    private static func key(_ body: [String: Any]?) -> ProgressKey? {
        (body?["libraryItemId"] as? String).map { ProgressKey(itemID: $0, episodeID: body?["episodeId"] as? String) }
    }

    private func answer(_ method: String, _ path: [String], _ body: [String: Any]?, _ content: [MediaEntry]) throws -> (Int, Data) {
        let name = body?["name"] as? String ?? "", description = (body?["description"] as? String)?.nonEmpty, key = Self.key(body)
        let keys = (body?["items"] as? [[String: Any]])?.compactMap(Self.key) ?? [], library = body?["libraryId"] as? String ?? "", now = tick()
        @Sendable func isThere(_ key: ProgressKey?, in library: String) -> Bool { content.contains { $0.id == key && $0.item.libraryId == library } }
        return try playlists.withLock { playlists in
            guard path.count > 1 else {
                guard keys.allSatisfy({ isThere($0, in: library) }) else { return (400, Data()) }
                playlists.append(SavedPlaylist(id: "playlist-\(now)", library: library, createdAt: now, name: name, description: description, keys: keys))
                return (200, try JSONEncoder().encode(PlaylistAnswer(playlists[playlists.count - 1], content)))
            }
            guard let index = playlists.firstIndex(where: { $0.id == path[1] }) else { return (404, Data()) }
            switch method {
            case "POST":
                guard let key, isThere(key, in: playlists[index].library), !playlists[index].keys.contains(key) else { return (400, Data()) }
                playlists[index].keys.append(key)
            case "DELETE":
                guard let place = playlists[index].keys.firstIndex(of: Self.key(path[3...])) else { return (404, Data()) }
                playlists[index].keys.remove(at: place)
            case "PATCH":
                playlists[index].description = description ?? playlists[index].description // saved before it looks at the items
                guard keys.count == playlists[index].keys.count, keys.allSatisfy({ isThere($0, in: playlists[index].library) }) else { return (400, Data()) }
                playlists[index].keys.sort { keys.firstIndex(of: $0) ?? -1 < keys.firstIndex(of: $1) ?? -1 }
            default:
                break
            }
            let answer = try JSONEncoder().encode(PlaylistAnswer(playlists[index], content))
            if playlists[index].keys.isEmpty { playlists.remove(at: index) } // it goes with its last one
            return (200, answer)
        }
    }
}

extension Fixture {
    /// Four books and the two episodes of a podcast, in two libraries.
    static let entries: [MediaEntry] = {
        let books = try! decode(ItemsPage.self, "items-page").results, show = try! decode(LibraryItem.self, "podcast-expanded")
        return books.map { MediaEntry(item: $0, episode: nil) } + show.media.episodes!.map { MediaEntry(item: show, episode: $0) }
    }()
}

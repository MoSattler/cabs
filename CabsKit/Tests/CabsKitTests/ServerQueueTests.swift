import Foundation
import Testing
@testable import CabsKit

/// The Queue out of playlists and back, and what two devices changed in it at once. Entries are
/// letters here: A to D, X and Y are in the podcasts' library, "Book" is in the audiobooks'.
@Suite struct ServerQueueTests {
    private static let book = try! Fixture.decode(ItemsPage.self, "items-page").results[0]

    private func keys(_ names: String) -> [ProgressKey] { names.split(separator: " ").map { ProgressKey(itemID: String($0)) } }
    private func names(_ keys: [ProgressKey]) -> String { keys.map(\.itemID).joined(separator: " ") }

    private func item(_ name: String) -> LibraryItem {
        LibraryItem(id: name, libraryId: name == "Book" ? "books" : "podcasts", mediaType: .book, addedAt: nil, updatedAt: 0, media: Self.book.media, recentEpisode: nil)
    }

    /// "A B C: 1, 2, 4" is a playlist of three with these places in its description.
    private func playlist(_ text: String, name: String = ServerQueue.name) -> Playlist {
        let parts = text.split(separator: ": ")
        return Playlist(
            id: text, libraryId: "", name: name, description: parts.count > 1 ? "Places in the Cabs Queue: \(parts[1])" : nil, createdAt: 0,
            items: keys(String(parts[0])).map { Playlist.Item(libraryItem: item($0.itemID), episode: nil) }
        )
    }

    private func server(_ podcasts: [String], _ audiobooks: [String]) -> ServerQueue {
        ServerQueue(libraries: [("podcasts", podcasts.map { playlist($0) }), ("books", audiobooks.map { playlist($0) })])
    }

    @Test func everyLibraryGetsItsPartWithItsPlaces() {
        let queue = keys("A B Book C").map { MediaEntry(item: item($0.itemID), episode: nil) }

        let podcasts = ServerQueue.part(of: queue, in: "podcasts"), books = ServerQueue.part(of: queue, in: "books")
        #expect(names(podcasts.keys) == "A B C" && podcasts.description == "Places in the Cabs Queue: 1, 2, 4")
        #expect(names(books.keys) == "Book" && books.description == "Places in the Cabs Queue: 3")
        #expect(ServerQueue.part(of: queue, in: "other").keys.isEmpty)
    }

    /// By either: people can rename a playlist, or change its description.
    @Test func aPlaylistIsCabsByItsNameOrItsDescription() {
        #expect(ServerQueue.isPart(playlist("A")))
        #expect(ServerQueue.isPart(playlist("A: 1", name: "Next")))
        #expect(!ServerQueue.isPart(playlist("A", name: "Next")))
    }

    /// The last copy is A B Book C.
    @Test(arguments: [
        ("A B C: 1, 2, 4", "Book: 3", "A B Book C"),
        ("C A B: 1, 2, 4", "Book: 3", "C A Book B"), // put in another order in the web app
        ("A B C D: 1, 2, 4", "Book: 3", "A B Book C D"), // D was added there
        ("A C: 1, 2, 4", "Book: 3", "A Book C"), // B was deleted on the server
        ("A B C: 1, 2, 3", "Book: 3", "A B C Book"), // the same number twice: the library listed first
        ("A B C: 1, 4, 2", "Book: 3", "A B Book C"), // numbers that don't rise, or can't be read
        ("A B C: 1, 2, four", "Book: 3", "A B Book C"),
        ("A B C: 1, , 4", "Book: 3", "A B Book C"),
        ("C A B", "Book: 3", "C A Book B"),
        ("A X C: 1, 2, 4, 5", "Book: 3", "A Book X C"), // X isn't in the last copy: right before C
        ("A C X Y: 1, 2, 4, 5, 6", "Book: 3", "A Book C X Y"), // nothing after them
    ])
    func thePlacesPutTheQueueTogether(podcasts: String, books: String, queue: String) {
        #expect(names(server([podcasts], [books]).keys(last: keys("A B Book C"))) == queue)
    }

    @Test func withoutALastCopyWhatHasNoPlaceGoesToTheEnd() {
        #expect(names(server(["A C: 1, 2, 4"], ["Book: 3"]).keys(last: [])) == "Book A C")
    }

    @Test func whatIsInTwoPlaylistsCountsOnce() {
        #expect(names(server(["A B: 1, 2", "B C: 1, 3"], []).keys(last: [])) == "A B C")
    }

    @Test(arguments: [
        ("A B C: 1, 2, 4", "Book: 3", true),
        ("A B C: 1, 2, 4", "Book: 4", false),
        ("A B C: 1, 2, 5", "Book: 3", false),
        ("A B C D: 1, 2, 4", "Book: 3", false),
        ("A C: 1, 2, 4", "Book: 3", false),
        ("A B C", "Book: 1", false),
    ])
    func thePlacesAddUpWhenNobodyIsWriting(podcasts: String, books: String, addsUp: Bool) {
        #expect(server([podcasts], [books]).addsUp == addsUp)
    }

    @Test func nothingAddsUpToo() {
        #expect(server([], []).addsUp)
        #expect(server([], []).keys(last: keys("A")).isEmpty)
    }

    @Test(arguments: [
        (here: "A D B Book", last: "A B Book C", server: "Book A B C", playing: "", queue: "Book A D B"), // the example of the issue
        (here: "C D A", last: "A B C", server: "A B C", playing: "", queue: "C D A"), // nothing new there
        (here: "A B C", last: "A B C", server: "C X A", playing: "", queue: "C X A"), // nothing new here
        (here: "A C", last: "A B C", server: "A B C X", playing: "", queue: "A C X"), // B was taken off here
        (here: "D A B", last: "A B", server: "X A B", playing: "", queue: "D X A B"), // Play Next on both
        (here: "A B C D", last: "A B C", server: "A B", playing: "", queue: "A B D"), // what was above it has gone there
        (here: "X A B", last: "A B", server: "A B X", playing: "", queue: "A B X"), // added on both: the place there
        (here: "C A B", last: "A B C", server: "A B", playing: "", queue: "A B"), // moved here, taken off there
        (here: "A B C", last: "A B C", server: "B C", playing: "A", queue: "A B C"), // plays here, taken off there
        (here: "A B C", last: "A B C", server: "B C A", playing: "A", queue: "A B C"), // plays here, moved there
        (here: "D A B", last: "A B", server: "B A", playing: "D", queue: "D B A"), // was just started here
        (here: "B", last: nil, server: "", playing: "A", queue: "B"), // was taken off here a moment ago, and stops
        (here: "B C", last: nil, server: "A B", playing: "", queue: "A B C"), // the first sync
        (here: "B C", last: nil, server: "A B", playing: "C", queue: "C A B"),
        (here: "A B", last: "A B", server: "", playing: "", queue: ""),
    ] as [(here: String, last: String?, server: String, playing: String, queue: String)])
    func whatChangedHereIsDoneToTheServersQueue(_ change: (here: String, last: String?, server: String, playing: String, queue: String)) {
        let result = keys(change.here).rebased(from: change.last.map(keys), onto: keys(change.server), playing: keys(change.playing).first)
        #expect(names(result) == change.queue)
    }

    /// Whatever was changed, on one side only: that is the Queue then.
    @Test func aChangeOnOneSideIsTakenAsItIs() {
        for _ in 0..<2000 {
            func some() -> [ProgressKey] { Array("ABCDEFGHIJ".shuffled().prefix(.random(in: 0...10))).map { ProgressKey(itemID: String($0)) } }
            let last = some(), changed = some()
            #expect(changed.rebased(from: last, onto: last, playing: nil) == changed)
            #expect(last.rebased(from: last, onto: changed, playing: nil) == changed)
        }
    }
}

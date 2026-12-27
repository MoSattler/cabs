#if os(macOS)
import AppKit
import os
import SwiftUI
import Testing
@testable import CabsKit

/// What is drawn for a book's cover, told by how red it is.
@MainActor
@Suite struct CoverTests {
    /// A book with its own place in the Caches folder.
    private let book: CabsKit.LibraryItem
    /// The cover the server has, and whether the server can be reached.
    private let cover = OSAllocatedUnfairLock(initialState: (data: Data(), isReachable: true))
    private let server: StubServer

    init() throws {
        let pride = try Fixture.decode(ItemsPage.self, "items-page").results[0]
        book = CabsKit.LibraryItem(id: "test-\(UUID().uuidString)", libraryId: "lib", mediaType: .book, addedAt: nil, updatedAt: 1000, media: pride.media, recentEpisode: nil)
        server = StubServer { [cover] _ in
            let cover = cover.withLock { $0 }
            guard cover.isReachable else { throw URLError(.cannotConnectToHost) }
            return (200, cover.data)
        }
        try serve(red: 0)
    }

    private func serve(red: CGFloat) throws {
        let data = try TestMP3.png(side: 20, red: red)
        cover.withLock { $0.data = data }
    }

    /// The names of the files kept for the book.
    private var files: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: CoverFiles.folder.path(percentEncoded: false))) ?? []
        return names.filter { $0.hasPrefix(book.id) }.sorted()
    }

    private func forget() {
        for name in files { try? FileManager.default.removeItem(at: CoverFiles.folder.appending(path: name)) }
    }

    /// The cover's red once `isTrue` of it (or a second has passed), nil for no picture. A new
    /// view each time, as on a screen opened again.
    private func red(of item: CabsKit.LibraryItem, once isTrue: (CGFloat?) -> Bool) async throws -> CGFloat? {
        let client = APIClient(credentials: server.credentials(), store: InMemoryCredentialStore(), transport: server.transport)
        let host = NSHostingView(rootView: CoverView(item: item, client: client, pixelWidth: 20, cornerRadius: 0).frame(width: 20, height: 20))
        host.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        var seen: CGFloat?
        for _ in 0..<50 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let color = bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB)
            seen = color.flatMap { $0.greenComponent > 0.4 ? $0.redComponent : nil }
            if isTrue(seen) { break }
        }
        return seen
    }

    /// The book has changed on the server, and so may have its cover. The last one shows until the
    /// new one is there: also while the server can't be reached, and after the app was closed.
    @Test func theLastCoverStaysUntilTheNewOneIsThere() async throws {
        defer { forget() }
        #expect(try await red(of: book) { $0 == 0 } == 0)
        #expect(try await red(of: book) { $0 == 0 } == 0)
        #expect(server.requests.count == 1, "kept")

        let changed = book.changed(at: 2000)
        try serve(red: 1)
        cover.withLock { $0.isReachable = false }
        #expect(try await red(of: changed) { $0 == 0 } == 0)
        #expect(server.requests.count == 2, "asked for a new one")

        cover.withLock { $0.isReachable = true }
        #expect(try await red(of: changed) { $0 == 1 } == 1)
        #expect(try await red(of: changed) { $0 == 1 } == 1)
        #expect(server.requests.count == 3)
    }

    /// A kept cover is good for the item as it was when it was fetched, and before. One file is kept
    /// for each size, under a name that later versions of the app have to find too.
    @Test func aKeptCoverIsCurrentUntilTheItemChanges() async throws {
        defer { forget() }
        let (first, second) = (Data("first".utf8), Data("second".utf8))
        #expect(await CoverFiles.kept(for: book, width: 20) == nil)
        await CoverFiles.keep(first, for: book, width: 20)
        await CoverFiles.keep(first, for: book, width: 40)
        #expect(files == ["\(book.id)-1000-20", "\(book.id)-1000-40"])

        let changed = book.changed(at: 2000)
        #expect(await CoverFiles.kept(for: book, width: 20)?.isCurrent == true)
        #expect(await CoverFiles.kept(for: changed, width: 20)?.data == first)
        #expect(await CoverFiles.kept(for: changed, width: 20)?.isCurrent == false)
        #expect(await CoverFiles.kept(for: changed, width: 60) == nil)

        await CoverFiles.keep(second, for: changed, width: 20)
        #expect(files == ["\(book.id)-1000-40", "\(book.id)-2000-20"])
        #expect(await CoverFiles.kept(for: changed, width: 20)?.data == second)
        #expect(await CoverFiles.kept(for: book, width: 20)?.data == second, "known here only as it was before")
        #expect(await CoverFiles.kept(for: book, width: 20)?.isCurrent == true)

        await CoverFiles.keep(first, for: book, width: 20)
        #expect(await CoverFiles.kept(for: changed, width: 20)?.data == second, "an answer for the item as it was before came last")
    }
}
#endif

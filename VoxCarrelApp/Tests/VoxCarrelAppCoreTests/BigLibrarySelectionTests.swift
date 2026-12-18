import Foundation
import Testing
import VoxCarrelFixtures
@testable import VoxCarrelAppCore
@testable import VoxCarrelCore

/// What one click on a book costs in a library the size a long-time listener has: the
/// inspector is filled on every selection, so nothing in it may read the whole library.
@Suite(.serialized)
struct BigLibrarySelectionTests {
    @Test(.timeLimit(.minutes(3)))
    func BLS1_selectingABookInABigLibraryIsQuick() async throws {
        let root = try makeTempDir()
        let store = try LibraryStore.opening(root)
        let books = try store.insert((0..<5_000).map { index in
            let author = "Author \(index % 800)"
            var book = Book(metadata: BookMetadata(title: "Title \(index)", authors: [author]))
            book.folderPath = "\(author)/Title \(index)"
            // Every tenth book is one of two editions of a work.
            if index % 10 < 2 { book.workKey = "work-\(index / 10)" }
            return (book, [BookFile(path: "\(author)/Title \(index)/Part 1.mp3", format: .mp3, role: .audio, position: 0)])
        })
        let ids = books.compactMap(\.id)
        for number in 0..<20 {
            let collection = try store.createCollection(name: "Collection \(number)")
            for id in ids[(number * 200)..<(number * 200 + 1_000)] { try store.add(bookId: id, toCollection: try #require(collection.id)) }
        }
        let worker = try LibraryWorker(libraryRoot: root)
        let picked = stride(from: 0, to: 4_000, by: 200).map { ids[$0] }
        let clock = ContinuousClock()
        var details: [BookDetail] = []
        let took = try await clock.measure {
            for id in picked { if let detail = try await worker.detail(bookId: id) { details.append(detail) } }
        }
        #expect(details.count == 20)
        // Book 1,000 (the sixth picked) is in collections 1 to 5; the first is in collection 0 only.
        #expect(details[5].collectionIds.count == 5)
        #expect(details[0].collectionIds.count == 1)
        #expect(details[0].otherEditions == ["Title 1"])
        #expect(took < .seconds(2))
    }

    /// After every change the window reads the sidebar, the undo label, the folder
    /// layout's sample book and the rows shown: together, quick in a big library.
    @Test(.timeLimit(.minutes(3)))
    func BLS2_aReloadOfABigLibraryIsQuick() async throws {
        let root = try makeTempDir()
        let store = try LibraryStore.opening(root)
        try store.insert((0..<5_000).map { index in
            let author = "Author \(index % 800)"
            var book = Book(metadata: BookMetadata(title: "Title \(index)", authors: [author]))
            book.folderPath = "\(author)/Title \(index)"
            // The one book with a series is the last by title.
            if index == 999 { book.series = "Late Series" }
            return (book, [BookFile(path: "\(author)/Title \(index)/Part 1.mp3", format: .mp3, role: .audio, position: 0)])
        })
        // The last change moved every file of the library: an import of all of it.
        _ = try store.recordBatch(label: "Import 5,000 books", moves: (0..<50_000).map { index in
            MoveRecord(
                from: "/Volumes/Inbox/Book \(index / 10)/Part \(index % 10).mp3",
                to: root.appendingPathComponent("Author \(index / 10 % 800)/Title \(index / 10)/Part \(index % 10).mp3").path,
                wasCopy: true)
        })
        let worker = try LibraryWorker(libraryRoot: root)
        // The first reload after the change works out what Undo would do; those after
        // it, as the owner goes on, do not again.
        #expect(try await worker.undoLabel() == "Import 5,000 books")
        let clock = ContinuousClock()
        var parts: [(String, Duration)] = []
        func time<T>(_ name: String, _ body: () async throws -> T) async rethrows -> T {
            var result: T?
            let took = try await clock.measure { result = try await body() }
            parts.append((name, took))
            return result!
        }
        _ = try await time("sidebar") { try await worker.sidebar() }
        _ = try await time("undoLabel") { try await worker.undoLabel() }
        let sample = try await time("layoutSample") { try await worker.layoutSample() }
        _ = try await time("rows") { try await worker.shownBooks(for: .allBooks, search: "") }
        print("BLS2", parts.map { "\($0.0) \($0.1)" }.joined(separator: ", "))
        #expect(sample?.metadata.series == "Late Series")
        #expect(try await worker.undoLabel() == "Import 5,000 books")
        #expect(parts.reduce(Duration.zero) { $0 + $1.1 } < .seconds(2))
    }
}

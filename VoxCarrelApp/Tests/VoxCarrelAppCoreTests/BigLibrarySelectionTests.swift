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
}

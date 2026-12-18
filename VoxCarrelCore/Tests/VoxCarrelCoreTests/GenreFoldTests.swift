import Foundation
import Testing
import VoxCarrelFixtures
@testable import VoxCarrelCore

/// One rule for which genre a book is in (`GenreName.key`): its case set aside in every
/// alphabet, its accents kept. The sidebar's count, the books a
/// click opens, a smart shelf and Statistics all keep it.
@Suite struct GenreFoldTests {
    private func library() throws -> LibraryService {
        let root = try makeTempDir().appendingPathComponent("Library", isDirectory: true)
        let service = LibraryService(store: try LibraryStore(libraryRoot: root))
        for (title, genre) in [("A", "Ésotérisme"), ("B", "ésotérisme"), ("C", "Esoterisme"), ("D", "ÉSOTÉRISME")] {
            var details = BookMetadata(title: title, authors: ["Someone"])
            details.genres = [genre]
            _ = try service.store.insert(Book(metadata: details, dateAdded: Date()), files: [])
        }
        return service
    }

    @Test func GF1_everyListOfAGenreAgrees() throws {
        let service = try library()
        #expect(GenreName.same("Ésotérisme", "ÉSOTÉRISME") && !GenreName.same("Ésotérisme", "Esoterisme"))
        let held = try service.store.books(where: .genre, equals: "ésotérisme").map(\.title).sorted()
        #expect(held == ["A", "B", "D"])
        #expect(try service.store.bookIds(inGenre: "Ésotérisme").count == 3)
        let shelf = SmartShelf(name: "S", conditions: [.genre("ÉSOTÉRISME")])
        #expect(try service.books(on: shelf).map(\.title).sorted() == ["A", "B", "D"])
        let figures = LibraryFigures.make(
            books: try service.store.books(), formats: [:], audioBookIds: [], ebookBookIds: [], comicBookIds: [])
        #expect(figures.byGenre.map(\.books).sorted() == [1, 3])
    }
}

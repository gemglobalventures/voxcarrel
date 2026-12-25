import Foundation
import Testing
import VoxCarrelCore
@testable import VoxCarrelAppCore

/// What the model tells the window so that it can show a change as movement.
@MainActor
@Suite struct MotionTests {
    // MARK: The books gliding to their new places

    @Test func aNewOrderOfTheSameListIsAMove() async throws {
        let h = try await Harness.demo()
        let before = h.model.itemsMove
        h.model.sort.ascending.toggle()
        await h.model.settle()
        #expect(h.model.itemsMove.count > before.count)
        #expect(h.model.itemsMove.staysInList)
    }

    @Test func anotherListIsNotAMoveWithinOne() async throws {
        let h = try await Harness.demo()
        let before = h.model.itemsMove
        h.model.sidebarSelection = .audiobooks
        await h.model.settle()
        #expect(h.model.itemsMove.count > before.count)
        #expect(!h.model.itemsMove.staysInList)
    }

    @Test func aBookWhoseDetailsChangeInPlaceDoesNotMove() async throws {
        let h = try await Harness.demo()
        let before = h.model.itemsMove
        await h.model.reloadAll()
        #expect(h.model.itemsMove == before)
    }

    // MARK: The covers of an import

    private func show(_ count: Int) -> ImportShow {
        ImportShow(books: (0..<count).map { ImportShow.Book(title: "Book \($0)", authors: ["Someone"], cover: nil) })
    }

    @Test func eachBookDoneWithTakesItsPlaceOnTheShelf() {
        var show = show(3)
        #expect(show.shelf.isEmpty && show.fraction == 0)
        show.advance(to: 1)
        #expect(show.shelf.map(\.book.title) == ["Book 0"])
        show.advance(to: 3)
        #expect(show.shelf.map(\.book.title) == ["Book 0", "Book 1", "Book 2"])
        #expect(show.fraction == 1)
    }

    @Test func theShelfHoldsOnlyTheLastFew() {
        var show = show(5_000)
        show.advance(to: 4_000)
        #expect(show.shelf.count == ImportShow.shelfLength)
        #expect(show.shelf.last?.book.title == "Book 3999")
        #expect(show.shelf.map(\.id) == Array(4_000 - ImportShow.shelfLength..<4_000))
    }

    @Test func aCountThatIsLateOrTooLargeChangesNothingItShouldNot() {
        var show = show(3)
        show.advance(to: 2)
        show.advance(to: 1)
        #expect(show.done == 2)
        show.advance(to: 9)
        #expect(show.done == 3 && show.shelf.count == 3)
        var none = ImportShow(books: [])
        none.advance(to: 1)
        #expect(none.fraction == 0 && none.shelf.isEmpty)
    }

    @Test func booksJustImportedAreNamedOnceTheyAreInTheLibrary() async throws {
        let h = try await Harness.empty()
        let inbox = try Harness.inbox()
        await h.model.beginImport([inbox.appendingPathComponent("Tidewater Chronicles")])
        #expect(h.model.landed.ids.isEmpty)
        await h.model.confirmImport()
        #expect(h.model.landed.count == 1)
        #expect(h.model.landed.ids == Set(h.model.rows.map(\.id)))
        #expect(!h.model.landed.ids.isEmpty)
        // The covers are let go of with the import.
        #expect(h.model.importShow == nil)
    }
}

import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// CP1–CP4: the command palette.
@MainActor
@Suite struct CommandPaletteTests {
    private func item(_ kind: PaletteItem.Kind, _ title: String, _ subtitle: String = "", id: String? = nil) -> PaletteItem {
        PaletteItem(id: id ?? title, kind: kind, title: title, subtitle: subtitle, action: .open)
    }

    @Test func CP1_whatIsTypedNarrowsTheListAndTheBestComesFirst() {
        let session = PaletteSession(items: [
            item(.command, "Check Files…", "Command"), item(.command, "Reveal in Finder", "Command"),
            item(.place, "Finished", "Go to"), item(.place, "Émile Zola", "Go to · Author"),
            item(.book, "The Finder’s Fee", "Ann Author"), item(.book, "Germinal", "Émile Zola"),
        ])
        // Nothing typed: what can be done and where to go, not every book.
        #expect(session.results.map(\.title) == ["Check Files…", "Reveal in Finder", "Finished", "Émile Zola"])
        // A title that begins with the words comes before one that only holds them; a word's beginning before its middle.
        session.query = "fin"
        #expect(session.results.map(\.title) == ["Finished", "Reveal in Finder", "The Finder’s Fee"])
        // No case and no accents; and a book is found by who wrote it.
        session.query = "ZOLA"
        #expect(session.results.map(\.title) == ["Émile Zola", "Germinal"])
        // Every word must be there, in any order.
        session.query = "fee finder"
        #expect(session.results.map(\.title) == ["The Finder’s Fee"])
        session.query = "finder zola"
        #expect(session.results.isEmpty && session.markedItem == nil)
    }

    @Test func CP2_theMarkMovesAndGoesBackToTheTopWhenTheWordsChange() {
        let session = PaletteSession(items: (1...60).map { item(.place, "Shelf \($0)") })
        // No more lines than fit.
        #expect(session.results.count == PaletteSession.limit && session.markedItem?.title == "Shelf 1")
        session.move(1)
        session.move(1)
        #expect(session.markedItem?.title == "Shelf 3")
        session.move(-5)
        #expect(session.marked == 0)
        session.move(500)
        #expect(session.marked == PaletteSession.limit - 1)
        session.query = "shelf 2"
        #expect(session.marked == 0 && session.markedItem?.title == "Shelf 2")
        session.mark(session.results[3])
        #expect(session.marked == 3)
    }

    @Test func CP3_thePaletteOffersWhatTheMenusWouldAndGoesWhereItIsTold() async throws {
        let h = try await Harness.demo()
        #expect(h.model.canShowPalette)
        await h.model.beginPalette()
        var session = try #require(h.model.palette)
        #expect(h.model.windowSheet(progressDue: false) == .palette(SheetObject(session)) && !h.model.canShowPalette)
        // With no book selected, nothing that acts on a book is offered; what acts on the library is.
        let titles = Set(session.results.map(\.title))
        #expect(!titles.contains("Open") && !titles.contains("Passport…") && !titles.contains("Remove…"))
        #expect(titles.contains(FileCheckText.menuTitle) && titles.contains("All Books") && titles.contains("Up Next"))
        // A place: the sidebar goes there, and the palette is gone.
        session.query = "audiobooks"
        let place = try #require(session.markedItem)
        #expect(place.action == .place(.audiobooks))
        await h.model.choose(place)
        await h.model.settle()
        #expect(h.model.palette == nil && h.model.sidebarSelection == .audiobooks)
        // A book that the list shown does not hold: the sidebar moves to where it is, and it is selected.
        let ebook = try #require(try h.store().books().first { book in
            try h.store().files(bookId: book.id ?? 0).allSatisfy { $0.role != .audio }
        })
        await h.model.beginPalette()
        session = try #require(h.model.palette)
        session.query = ebook.title
        let found = try #require(session.results.first { $0.kind == .book })
        #expect(found.action == .book(ebook.id ?? 0) && found.subtitle == ebook.authors.joined(separator: ", "))
        await h.model.choose(found)
        await h.model.settle()
        #expect(h.model.selection == [ebook.id ?? 0] && h.model.sidebarSelection == .allBooks)
    }

    @Test func CP4_withABookSelectedItsCommandsAreOfferedAndRun() async throws {
        let h = try await Harness.demo()
        let row = try #require(h.model.rows.first { $0.hasFiles && $0.book.readStatus == .unread })
        try await h.select(row.book.title)
        await h.model.beginPalette()
        var session = try #require(h.model.palette)
        let titles = session.results.map(\.title)
        #expect(titles.contains("Open") && titles.contains("Quick Look") && titles.contains("Passport…") && titles.contains("Reveal in Finder"))
        // Commands come before places.
        #expect(session.results.first?.kind == .command)
        session.query = "mark finished"
        let mark = try #require(session.markedItem)
        #expect(mark.action == .mark(.finished))
        await h.model.choose(mark)
        await h.model.settle()
        #expect(try h.book(row.id).readStatus == .finished && h.model.palette == nil)
        // Another sheet is what the command opens, once the palette has gone.
        await h.model.beginPalette()
        session = try #require(h.model.palette)
        session.query = "passport"
        await h.model.choose(try #require(session.markedItem))
        #expect(h.model.palette == nil && h.model.passport?.title == row.book.title)
        // One sheet at a time.
        #expect(!h.model.canShowPalette)
        await h.model.beginPalette()
        #expect(h.model.palette == nil)
    }
}

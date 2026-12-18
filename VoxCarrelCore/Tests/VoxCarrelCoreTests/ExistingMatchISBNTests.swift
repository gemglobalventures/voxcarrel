import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// Matching a row from a list to a book already in the library by ISBN.
@Suite struct ExistingMatchISBNTests {
    typealias F = LibraryFixture

    /// Adds a book owned elsewhere under a "Reading history" copy; returns its id.
    func add(_ f: F, _ title: String, _ author: String, isbn: String? = nil, asin: String? = nil) throws -> Int64 {
        var m = F.meta(title, author)
        m.isbn = isbn
        m.asin = asin
        let copy = ExternalCopy(kind: .other, form: .audio, placeName: "Reading history")
        guard case .added(let id) = try f.service.addExternalBook(metadata: m, cover: nil, copy: copy) else {
            throw F.FixtureError.unexpectedOutcome
        }
        return id
    }

    @Test func sameISBNMatchesWhateverTheTitle() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert", isbn: "9780441013593")
        var probe = F.meta("Quite Another Title", "Someone Else")
        probe.isbn = "9780441013593"
        let match = try #require(try f.service.existingMatches(for: probe))
        #expect(match.book.id == id)
        #expect(match.strength == .isbn)
        #expect(try f.service.existingMatch(for: probe)?.id == id)
    }

    @Test func tenAndThirteenDigitFormsAgree() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert", isbn: "9780441013593")
        var probe = F.meta("Other", "Someone")
        probe.isbn = "0441013597"
        #expect(try f.service.existingMatches(for: probe)?.book.id == id)
        let g = try F()
        let second = try add(g, "Dune", "Frank Herbert", isbn: "0-441-01359-7")
        probe.isbn = "978-0-441-01359-3"
        #expect(try g.service.existingMatches(for: probe)?.book.id == second)
    }

    @Test func asinStillComesFirst() throws {
        let f = try F()
        _ = try add(f, "Book One", "Ann Author", isbn: "9780441013593")
        let byASIN = try add(f, "Book Two", "Bob Author", asin: "B0ASINONE1")
        var probe = F.meta("Unrelated", "Nobody")
        probe.asin = "B0ASINONE1"
        probe.isbn = "9780441013593"
        let match = try #require(try f.service.existingMatches(for: probe))
        #expect(match.book.id == byASIN)
        #expect(match.strength == .audibleID)
    }

    @Test func noISBNFallsBackToTitleAndAuthor() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert", isbn: "9780441013593")
        let match = try #require(try f.service.existingMatches(for: F.meta("Dune", "Frank Herbert")))
        #expect(match.book.id == id)
        #expect(match.strength == .sure)
        var wrong = F.meta("Unrelated", "Nobody")
        wrong.isbn = "9780000000002"
        #expect(try f.service.existingMatches(for: wrong) == nil)
    }

    @Test func twoBooksWithOneISBNIsNotAMatch() throws {
        let f = try F()
        let first = try add(f, "Dune", "Frank Herbert")
        let second = try add(f, "Dune (Anniversary)", "Frank Herbert Jr")
        // Adding a book with an ISBN the library has joins it, so the second ISBN is set by an edit.
        for (id, isbn) in [(first, "9780441013593"), (second, "0441013597")] {
            var edit = BookEdit(book: try #require(try f.store.book(id: id)))
            edit.metadata.isbn = isbn
            _ = try f.service.save([edit])
        }
        var probe = F.meta("Different", "Someone")
        probe.isbn = "9780441013593"
        #expect(try f.service.existingMatches(for: probe) == nil)
        #expect(try f.service.existingMatch(for: probe) == nil)
    }

    @Test func differentASINsAreDifferentThingsWhateverTheISBN() throws {
        let f = try F()
        _ = try add(f, "Dune", "Frank Herbert", isbn: "9780441013593", asin: "B0ASINONE1")
        var probe = F.meta("Different", "Someone")
        probe.isbn = "9780441013593"
        probe.asin = "B0ASINTWO2"
        #expect(try f.service.existingMatches(for: probe) == nil)
    }

    @Test func aBookWithAnASINStillMatchesDetailsWithNone() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert", isbn: "9780441013593", asin: "B0ASINONE1")
        var probe = F.meta("Different", "Someone")
        probe.isbn = "9780441013593"
        let match = try #require(try f.service.existingMatches(for: probe))
        #expect(match.book.id == id)
        #expect(match.strength == .isbn)
    }
}

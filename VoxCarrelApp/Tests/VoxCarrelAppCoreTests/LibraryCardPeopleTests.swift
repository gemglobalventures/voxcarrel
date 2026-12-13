import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// A library card made for one person.
@MainActor
@Suite struct LibraryCardPeopleTests {
    private func noon(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    /// Amy has read two rated books in 2031 and the owner a third. Statistics shows Amy's
    /// figures; Amy's id and her books.
    private func amysYear(_ h: Harness) async throws -> (amy: Int64, books: [String]) {
        let amy = try h.store().addPatron(named: "Amy").id
        let titles = Array(h.model.rows.map(\.book.title).prefix(3))
        for title in titles {
            var book = try #require(try h.store().book(id: try h.id(title)))
            book.rating = 4
            try h.store().update(book)
        }
        for title in titles.prefix(2) {
            try h.store().addReading(toBook: try h.id(title), on: noon(2031, 3, 1), basis: .byHand, for: amy)
        }
        try h.store().addReading(toBook: try h.id(titles[2]), on: noon(2031, 3, 2), basis: .byHand)
        await h.model.statistics.reload()
        h.model.statistics.who = .patron(amy)
        return (amy, Array(titles.prefix(2)))
    }

    /// The card of 2031 for Amy, named Maya on it, and the title of the owner's card of that year.
    private func amysCard(
        hidden: Set<String> = []
    ) async throws -> (card: LibraryCardContent, amysBooks: [String], ownersTitle: String) {
        let h = try await Harness.demo()
        let (amy, books) = try await amysYear(h)
        let stats = h.model.statistics
        let source = stats.source
        let card = LibraryCardContent.year(
            2031, figures: stats.reading, readings: source.readings, books: source.books, of: .patron(amy),
            name: "Maya", choices: .init(hidden: hidden))
        let owners = LibraryCardContent.year(
            2031, figures: stats.reading, readings: source.readings, books: source.books, of: .owner)
        return (card, books, owners.title)
    }

    @Test func aPersonsCardCarriesTheirNameAndTheirBooks() async throws {
        let (card, amysBooks, ownersTitle) = try await amysCard()
        #expect(card.title.localizedCaseInsensitiveContains("Maya"))
        #expect(!ownersTitle.localizedCaseInsensitiveContains("Maya"))
        #expect(card.rows.map(\.middle).sorted() == amysBooks.sorted())
        #expect(card.rows.allSatisfy { $0.stars == 0 })
    }

    @Test func theNameCanBeLeftOff() async throws {
        let (card, _, ownersTitle) = try await amysCard(hidden: [LibraryCardContent.nameKey])
        #expect(card.title == ownersTitle)
    }

    @Test func theFileIsNamedOnlyWhileTheNameIsOnTheCard() async throws {
        let h = try await Harness.demo()
        _ = try await amysYear(h)
        let session = LibraryCardSession(model: h.model, start: .year(2031))
        #expect(session.suggestedFileName.hasSuffix(" Amy.png"))
        session.set(LibraryCardContent.nameKey, shown: false)
        #expect(session.suggestedFileName == LibraryCardText.fileName(for: .year(2031)))
    }
}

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

    /// Amy has read two rated books in 2031 and the owner a third; the card of 2031 for Amy.
    private func amysCard(hidden: Set<String> = []) async throws -> (card: LibraryCardContent, amysBooks: [String]) {
        let h = try await Harness.demo()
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
        let stats = h.model.statistics
        await stats.reload()
        stats.who = .patron(amy)
        let source = stats.source
        let card = LibraryCardContent.year(
            2031, figures: stats.reading, readings: source.readings, books: source.books, of: .patron(amy),
            name: "Maya", choices: .init(hidden: hidden))
        return (card, Array(titles.prefix(2)))
    }

    @Test func aPersonsCardCarriesTheirNameAndTheirBooks() async throws {
        let (card, amysBooks) = try await amysCard()
        #expect(card.title == "LIBRARY CARD · 2031 · MAYA")
        #expect(card.rows.map(\.middle).sorted() == amysBooks.sorted())
        #expect(card.rows.allSatisfy { $0.stars == 0 })
    }

    @Test func theNameCanBeLeftOff() async throws {
        let (card, _) = try await amysCard(hidden: [LibraryCardContent.nameKey])
        #expect(card.title == "LIBRARY CARD · 2031")
    }
}

import Foundation
import Testing
@testable import VoxCarrelCore

/// Each person's goal, which of their badges have been announced, and the dates of their
/// marks, kept in the library.
@Suite struct BadgeSettingsTests {
    typealias F = LibraryFixture

    @Test func aGoalIsEachPersonsOwnAndCanBeCleared() throws {
        let f = try F()
        let amy = try f.store.addPatron(named: "Amy").id
        #expect(try f.store.readingGoal(for: .owner) == nil)
        try f.store.setReadingGoal(ReadingGoal(books: 24, since: 2026), for: .owner)
        try f.store.setReadingGoal(ReadingGoal(books: 6, since: 2025), for: .patron(amy))
        #expect(try f.store.readingGoal(for: .owner) == ReadingGoal(books: 24, since: 2026))
        #expect(try f.store.readingGoal(for: .patron(amy)) == ReadingGoal(books: 6, since: 2025))
        // Everyone together has no goal.
        #expect(try f.store.readingGoal(for: .everyone) == nil)
        try f.store.setReadingGoal(nil, for: .owner)
        #expect(try f.store.readingGoal(for: .owner) == nil)
    }

    @Test func announcedBadgesAreNilUntilFirstKept() throws {
        let f = try F()
        #expect(try f.store.announcedBadges(for: .owner) == nil)
        try f.store.setAnnouncedBadges([], for: .owner)
        #expect(try f.store.announcedBadges(for: .owner) == [])
        try f.store.setAnnouncedBadges([.firstBook, .tenBooks], for: .owner)
        #expect(try f.store.announcedBadges(for: .owner) == [.firstBook, .tenBooks])
        #expect(try f.store.announcedBadges(for: .patron(9)) == nil)
    }

    @Test func markDatesAreThePersonsOwn() throws {
        let f = try F()
        let id = try #require(try f.store.insert(Book(metadata: BookMetadata(title: "Dune", authors: ["F"])), files: []).id)
        var dated = IncomingHighlight(sourceId: "o1", text: "One")
        dated.madeAt = Date(timeIntervalSince1970: 1_000_000)
        try f.service.keepHighlights([dated, IncomingHighlight(sourceId: "o2", text: "Two")], from: .gleeman, ofBook: id)
        let amy = try f.store.addPatron(named: "Amy").id
        try f.service.keepMarks([IncomingHighlight(sourceId: "a1", text: "A")], from: .gleeman, ofBook: id, for: amy)
        #expect(try f.store.markDates(for: .owner).count == 2)
        #expect(try f.store.markDates(for: .owner).contains(Date(timeIntervalSince1970: 1_000_000)))
        #expect(try f.store.markDates(for: .patron(amy)).count == 1)
        #expect(try f.store.markDates(for: .everyone).count == 3)
    }
}

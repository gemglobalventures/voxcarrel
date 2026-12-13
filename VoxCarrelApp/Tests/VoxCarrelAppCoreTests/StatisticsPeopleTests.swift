import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

/// The Statistics page for one person, for the owner, or for everyone.
@MainActor
@Suite struct StatisticsPeopleTests {
    private func noon(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func titles(_ h: Harness) -> [String] {
        h.model.rows.map(\.book.title)
    }

    /// Gives these books (by title) a reading each on the day, for the person or the owner.
    @discardableResult
    private func read(
        _ h: Harness, _ titles: [String], on day: Date, by patron: Int64? = nil, basis: BookEvent.Basis = .byHand
    ) throws -> [Int64] {
        try titles.map { try h.store().addReading(toBook: try h.id($0), on: day, basis: basis, for: patron).id }
    }

    private func stats(_ h: Harness) async -> StatisticsModel {
        let stats = h.model.statistics
        await stats.reload()
        return stats
    }

    /// Amy has read two books in 2031 and the owner one; Amy's id.
    private func amyAndTheOwner(_ h: Harness) throws -> Int64 {
        let amy = try h.store().addPatron(named: "Amy").id
        let titles = titles(h)
        try read(h, [titles[0], titles[1]], on: noon(2031, 3, 1), by: amy)
        try read(h, [titles[2]], on: noon(2031, 3, 1))
        return amy
    }

    @Test func withOnePersonThereIsNoPicker() async throws {
        let h = try await Harness.demo()
        let stats = await stats(h)
        #expect(!stats.showsPeople)
        #expect(stats.who == .owner)
    }

    @Test func pickingAPersonShowsTheirFiguresOnly() async throws {
        let h = try await Harness.demo()
        let amy = try amyAndTheOwner(h)
        let stats = await stats(h)
        #expect(stats.showsPeople)
        stats.who = .patron(amy)
        #expect(stats.reading.books == 2)
        #expect(stats.years.first == 2031)
        stats.who = .owner
        #expect(stats.reading.books == 1)
    }

    @Test func everyoneCountsThemAll() async throws {
        let h = try await Harness.demo()
        _ = try amyAndTheOwner(h)
        let stats = await stats(h)
        stats.who = .everyone
        #expect(stats.reading.books == 3)
    }

    @Test func theLibraryInFiguresDoesNotFollowThePicker() async throws {
        let h = try await Harness.demo()
        let amy = try amyAndTheOwner(h)
        let stats = await stats(h)
        let before = stats.library
        stats.who = .patron(amy)
        #expect(stats.library == before)
    }

    @Test func aCrowdedDayIsOnePersons() async throws {
        let h = try await Harness.demo()
        let amy = try h.store().addPatron(named: "Amy").id
        try read(h, Array(titles(h).prefix(6)), on: noon(2026, 3, 3), by: amy, basis: .recovered)
        let stats = await stats(h)
        #expect(stats.crowded.isEmpty)
        stats.who = .patron(amy)
        #expect(stats.crowded.count == 1)
        stats.who = .everyone
        #expect(stats.crowded.isEmpty)
    }

    /// "They Were" on Amy's crowded day leaves the owner's crowded day of that date offered, and the other way round.
    @Test(arguments: [true, false])
    func dismissingOnePersonsDayLeavesTheOthers(_ amysFirst: Bool) async throws {
        let h = try await Harness.demo()
        let amy = try h.store().addPatron(named: "Amy").id
        let day = noon(2026, 3, 3)
        let shelf = Array(titles(h).prefix(6))
        try read(h, shelf, on: day, by: amy, basis: .recovered)
        try read(h, shelf, on: day, basis: .recovered)
        let stats = await stats(h)
        let first: ReadingsOf = amysFirst ? .patron(amy) : .owner
        let second: ReadingsOf = amysFirst ? .owner : .patron(amy)
        stats.who = first
        stats.dismiss(try #require(stats.crowded.first))
        #expect(stats.crowded.isEmpty)
        stats.who = second
        #expect(stats.crowded.count == 1)
    }

    @Test func markingAmysDayUnknownLeavesTheOwnersDates() async throws {
        let h = try await Harness.demo()
        let amy = try h.store().addPatron(named: "Amy").id
        let day = noon(2026, 3, 3)
        let titles = titles(h)
        try read(h, Array(titles.prefix(6)), on: day, by: amy, basis: .recovered)
        let owners = try read(h, [titles[0]], on: day)
        let stats = await stats(h)
        stats.who = .patron(amy)
        await stats.markUnknown(try #require(stats.crowded.first))
        let readings = try h.store().allReadings()
        #expect(readings.first { $0.id == owners[0] }?.finished == day)
        #expect(readings.filter { $0.patronId == amy }.allSatisfy { $0.finished == nil })
        // What was marked, and the way to put it back, are shown with Amy's figures only.
        #expect(stats.markedMessage != nil && stats.canPutBack)
        stats.who = .owner
        #expect(stats.markedMessage == nil && !stats.canPutBack)
        stats.who = .patron(amy)
        #expect(stats.markedMessage != nil && stats.canPutBack)
    }

    /// Picking another person while Amy's dates are being marked leaves what was marked
    /// with Amy: Put Back is offered with her figures only and gives her readings their day.
    @Test func switchingWhileMarkingKeepsTheMarkWithThePersonMarked() async throws {
        let h = try await Harness.demo()
        let amy = try h.store().addPatron(named: "Amy").id
        let day = noon(2026, 3, 3)
        let amys = try read(h, Array(titles(h).prefix(6)), on: day, by: amy, basis: .recovered)
        let stats = await stats(h)
        stats.who = .patron(amy)
        let crowded = try #require(stats.crowded.first)
        let marking = Task { await stats.markUnknown(crowded) }
        await Task.yield()
        stats.who = .owner
        await marking.value
        #expect(try h.store().allReadings().filter { $0.patronId == amy }.allSatisfy { $0.finished == nil })
        #expect(!stats.canPutBack)
        stats.who = .patron(amy)
        #expect(stats.canPutBack)
        await stats.putBack()
        let readings = try h.store().allReadings()
        #expect(amys.allSatisfy { id in readings.first { $0.id == id }?.finished == day })
        // The day was dealt with for Amy, so it is not offered to her again.
        #expect(stats.crowded.isEmpty)
    }

    @Test func aPersonWithNoReadingsLeavesTheWayBackToTheOwner() async throws {
        let h = try await Harness.demo()
        _ = try amyAndTheOwner(h)
        let nobody = try h.store().addPatron(named: "Ben").id
        let stats = await stats(h)
        stats.who = .patron(nobody)
        #expect(stats.reading.books == 0 && stats.years.isEmpty)
        #expect(stats.showsPeople)
        #expect(stats.nothingReadText.contains("Ben"))
        stats.who = .owner
        #expect(stats.year == 2031)
        #expect(stats.reading.books == 1)
    }

    @Test func aRemovedPersonGivesWayToTheOwner() async throws {
        let h = try await Harness.demo()
        let amy = try amyAndTheOwner(h)
        let stats = await stats(h)
        stats.who = .patron(amy)
        try h.store().removePatron(id: amy)
        await stats.reload()
        #expect(stats.who == .owner)
        #expect(!stats.showsPeople)
        stats.who = .everyone
        #expect(stats.reading.books == 3)
    }
}

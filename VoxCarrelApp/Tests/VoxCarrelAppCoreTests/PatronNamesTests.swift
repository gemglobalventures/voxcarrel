import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// A person's name in the inspector's Read list, in a book's history and in the reading history import.
@MainActor
@Suite struct PatronNamesTests {
    private let title = "The Cartographer's Daughter"
    private let day: (Date) -> String = { "day \(Int($0.timeIntervalSince1970) / 86_400)" }

    private func noon(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func maya(_ h: Harness) async throws -> Int64 {
        await h.model.addPatron(named: "Maya")
        return try #require(h.model.patrons.last).id
    }

    @Test func theReadListNamesWhoeverIsNotTheOwner() async throws {
        let h = try await Harness.demo()
        let maya = try await maya(h)
        let id = try h.id(title)
        try h.store().addReading(toBook: id, on: noon(2026, 3, 1), basis: .byHand)
        try h.store().addReading(toBook: id, on: noon(2026, 3, 2), basis: .byHand, for: maya)
        _ = try await h.select(title)
        #expect(h.model.readingsOfSelected.map(\.who) == [nil, "Maya"])
    }

    @Test func aRemovedPersonIsStillNamed() async throws {
        let h = try await Harness.demo()
        let maya = try await maya(h)
        let id = try h.id(title)
        try h.store().addReading(toBook: id, on: noon(2026, 3, 2), basis: .byHand, for: maya)
        await h.model.removePatron(id: maya)
        _ = try await h.select(title)
        #expect(h.model.readingsOfSelected.map(\.who) == ["Maya"])
    }

    @Test func addingAReadingForSomeoneLeavesTheStatusAlone() async throws {
        let h = try await Harness.demo()
        let maya = try await maya(h)
        let id = try await h.select(title)
        await h.model.setReadStatus(.unread, for: [id])
        await h.model.addReading(on: noon(2026, 4, 1), for: maya)
        #expect(h.model.readingsOfSelected.map(\.who) == ["Maya"])
        #expect(try h.book(id).readStatus == .unread)
        #expect(h.model.rows.first { $0.book.id == id }?.book.readStatus == .unread)
    }

    @Test func theHistorySaysWhoStartedAndFinished() {
        let names: [Int64: String] = [5: "Maya"]
        func line(_ kind: BookEventKind, unknown: Bool = false, patron: Int64?, names: [Int64: String]) -> String {
            var detail: [String: String] = [:]
            if let patron { detail[BookEvent.patronKey] = String(patron) }
            if unknown { detail[BookEvent.dateUnknownKey] = "1" }
            let event = BookEvent(
                bookId: 7, title: "T", kind: kind, at: Date(timeIntervalSince1970: 86_400 * 3), basis: .seen, detail: detail)
            return PassportText.line(for: event, names: names, day: day)
        }
        #expect(line(.started, patron: nil, names: names) == "Started")
        #expect(line(.started, patron: 5, names: names) == "Started by Maya")
        #expect(line(.finished, patron: nil, names: names) == "Finished")
        #expect(line(.finished, patron: 5, names: names) == "Finished by Maya")
        #expect(line(.finished, unknown: true, patron: 5, names: names) == "Finished by Maya, date unknown")
        #expect(line(.finished, unknown: true, patron: nil, names: names) == "Finished, date unknown")
        #expect(line(.started, patron: 9, names: names) == "Started by someone else")

        let editions = [PassportEdition(book: { var b = Book(metadata: BookMetadata(title: "T")); b.id = 7; return b }(), files: [])]
        let events = [
            BookEvent(
                bookId: 7, title: "T", kind: .finished, at: Date(timeIntervalSince1970: 86_400), basis: .seen,
                detail: [BookEvent.patronKey: "5"])
        ]
        let passport = Passport.make(editions: editions, first: 7, events: events, names: names, day: day)
        #expect(passport?.history.map(\.text) == ["Finished by Maya"])
    }

    private func openedForMaya(_ h: Harness) async throws -> (ReadingHistorySession, Int64) {
        let maya = try await maya(h)
        let store = try h.store()
        for (title, author) in [("Kim", "Rudyard Kipling"), ("Dracula", "Bram Stoker")] {
            var book = Book(metadata: BookMetadata(title: title, authors: [author]), folderPath: nil, needsAttention: false)
            book.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
            try store.insert(book, files: [])
        }
        await h.model.reloadAll()
        let url = h.root.appendingPathComponent("export.csv")
        try ReadingHistoryAppTests.goodreads.write(to: url, atomically: true, encoding: .utf8)
        await h.model.beginReadingHistory(fromFile: url)
        let first = try #require(h.model.readingHistory)
        await first.confirm()
        first.cancel()
        await h.model.beginReadingHistory(fromFile: url)
        return (try #require(h.model.readingHistory), maya)
    }

    @Test func choosingAPersonReworksTheReview() async throws {
        let h = try await Harness.empty()
        let (session, maya) = try await openedForMaya(h)
        guard case .review(let before) = session.stage else { Issue.record("stage is \(session.stage)"); return }
        #expect(before.matched.isEmpty)
        await session.choose(patron: maya)
        #expect(session.patronId == maya)
        guard case .review(let after) = session.stage else { Issue.record("stage is \(session.stage)"); return }
        #expect(!after.matched.isEmpty)
    }

    @Test func confirmBringsItInForThePersonChosen() async throws {
        let h = try await Harness.empty()
        let (session, maya) = try await openedForMaya(h)
        let before = try h.store().allReadings().count
        await session.choose(patron: maya)
        await session.confirm()
        guard case .done = session.stage else { Issue.record("stage is \(session.stage)"); return }
        let added = try h.store().allReadings().filter { $0.patronId == maya }
        #expect(!added.isEmpty)
        #expect(try h.store().allReadings().count == before + added.count)
        #expect(try h.store().allReadings().filter { $0.patronId == nil }.count == before)
    }
}

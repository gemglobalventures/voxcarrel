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

    @Test func theHistorySaysWhoStartedAndFinished() throws {
        let names: [Int64: String] = [5: "Maya"]
        func line(_ kind: BookEventKind, unknown: Bool = false, patron: Int64?, names: [Int64: String]) -> String {
            var detail: [String: String] = [:]
            if let patron { detail[BookEvent.patronKey] = String(patron) }
            if unknown { detail[BookEvent.dateUnknownKey] = "1" }
            let event = BookEvent(
                bookId: 7, title: "T", kind: kind, at: Date(timeIntervalSince1970: 86_400 * 3), basis: .seen, detail: detail)
            return PassportText.line(for: event, names: names, day: day)
        }
        // A line of someone else's names them; the owner's says what it said before there were people.
        for kind in [BookEventKind.started, .finished] {
            for unknown in kind == .finished ? [false, true] : [false] {
                let owners = line(kind, unknown: unknown, patron: nil, names: names)
                #expect(owners == line(kind, unknown: unknown, patron: nil, names: [:]))
                #expect(!owners.contains("Maya"))
                let mayas = line(kind, unknown: unknown, patron: 5, names: names)
                #expect(mayas.contains("Maya"))
                #expect(mayas != owners)
                // Someone with no name here is not named, nor taken for the owner.
                let unnamed = line(kind, unknown: unknown, patron: 9, names: names)
                #expect(!unnamed.contains("Maya"))
                #expect(unnamed != owners)
            }
        }

        let editions = [PassportEdition(book: { var b = Book(metadata: BookMetadata(title: "T")); b.id = 7; return b }(), files: [])]
        let events = [
            BookEvent(
                bookId: 7, title: "T", kind: .finished, at: Date(timeIntervalSince1970: 86_400), basis: .seen,
                detail: [BookEvent.patronKey: "5"])
        ]
        let passport = Passport.make(editions: editions, first: 7, events: events, names: names, day: day)
        let history = try #require(passport?.history.map(\.text))
        #expect(history.count == 1)
        #expect(history.first?.contains("Maya") == true)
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

    /// Bring In does nothing while the review is being worked out again for the person just
    /// picked, and the review that then arrives is the one shown.
    @Test func bringInWaitsWhileTheReviewIsReworked() async throws {
        let h = try await Harness.empty()
        let (session, maya) = try await openedForMaya(h)
        let before = try h.store().allReadings()
        let choosing = Task { await session.choose(patron: maya) }
        while session.patronId != maya { await Task.yield() }
        await session.confirm()
        #expect(try h.store().allReadings() == before)
        await choosing.value
        guard case .review(let report) = session.stage else { Issue.record("stage is \(session.stage)"); return }
        #expect(!report.matched.isEmpty)
        await session.confirm()
        #expect(try h.store().allReadings().contains { $0.patronId == maya })
    }

    /// A person picked and then overtaken by a pick that fails leaves the person whose review
    /// is shown picked, and Bring In brings in for that person only.
    @Test func aFailedPickAfterAnotherLeavesThePersonShown() async throws {
        let h = try await Harness.empty()
        let (session, maya) = try await openedForMaya(h)
        guard case .review(let shown) = session.stage else { Issue.record("stage is \(session.stage)"); return }
        let before = try h.store().allReadings()
        let choosing = Task { await session.choose(patron: maya) }
        while session.patronId != maya { await Task.yield() }
        await session.choose(patron: maya + 1000)
        await choosing.value
        #expect(session.stage == .review(shown))
        #expect(session.patronId == nil)
        #expect(session.canBringIn)
        await session.confirm()
        #expect(try h.store().allReadings().filter { $0.patronId == maya }.isEmpty)
        #expect(try h.store().allReadings().filter { $0.patronId == nil }.count == before.filter { $0.patronId == nil }.count)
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

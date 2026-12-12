import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// The "Read" list of the inspector: a book's readings, added, redated and removed, and the
/// passport's wording of them.
@MainActor
@Suite struct ReadingsEditorTests {
    private let title = "The Cartographer's Daughter"

    private func noon(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func text(_ date: Date) -> String { ReadingLine.dayText(date) }

    @Test func aFinishedBookListsItsReading() async throws {
        let h = try await Harness.demo()
        let id = try h.id(title)
        try h.store().addReading(toBook: id, on: noon(2026, 3, 1), basis: .byHand)
        _ = try await h.select(title)
        #expect(h.model.readingsOfSelected.map(\.text) == [text(noon(2026, 3, 1))])
    }

    @Test func theDayIsWordedInFull() {
        let utc = TimeZone(identifier: "UTC")!
        let date = Date(timeIntervalSince1970: 1_772_366_400)  // 1 March 2026, 12:00 UTC
        #expect(ReadingLine.dayText(date, locale: Locale(identifier: "en_GB"), timeZone: utc) == "1 March 2026")
    }

    @Test func addingOneWithNoDate() async throws {
        let h = try await Harness.demo()
        let id = try await h.select(title)
        let before = h.model.readingsOfSelected.count
        await h.model.addReading(on: nil)
        #expect(h.model.readingsOfSelected.count == before + 1)
        #expect(h.model.readingsOfSelected.last?.text == "Date unknown")
        let added = try #require(try h.store().readings(forBook: id).last)
        #expect(added.finished == nil && added.basis == .byHand)
    }

    @Test func addingOneOnADayStoresItAtNoon() async throws {
        let h = try await Harness.demo()
        let id = try await h.select(title)
        let morning = Calendar.current.date(from: DateComponents(year: 2026, month: 5, day: 9, hour: 1))!
        await h.model.addReading(on: morning)
        let added = try #require(try h.store().readings(forBook: id).last)
        #expect(added.finished == noon(2026, 5, 9))
    }

    @Test func changingADate() async throws {
        let h = try await Harness.demo()
        let id = try h.id(title)
        let reading = try h.store().addReading(toBook: id, on: noon(2026, 3, 1), basis: .byHand)
        _ = try await h.select(title)
        await h.model.changeReading(id: reading.id, to: noon(2026, 4, 2))
        #expect(h.model.readingsOfSelected.map(\.text) == [text(noon(2026, 4, 2))])
        let book = try #require(h.detail?.row.book)
        #expect(book.readDateLines().contains { $0.hasPrefix("Finished") && $0.contains("2026") })
        #expect(book.dateFinished == noon(2026, 4, 2))
    }

    @Test func removingOne() async throws {
        let h = try await Harness.demo()
        let id = try h.id(title)
        let reading = try h.store().addReading(toBook: id, on: noon(2026, 3, 1), basis: .byHand)
        _ = try await h.select(title)
        await h.model.removeReading(id: reading.id)
        #expect(!h.model.readingsOfSelected.contains { $0.id == reading.id })
        #expect(try h.store().readings(forBook: id).isEmpty)
    }

    @Test func aBookMarkedUnreadStillListsWhatTheHistoryHolds() async throws {
        let h = try await Harness.demo()
        let id = try h.id(title)
        try h.store().addReading(toBook: id, on: noon(2026, 3, 1), basis: .byHand)
        _ = try await h.select(title)
        await h.model.setReadStatus(.unread, for: [id])
        #expect(try h.book(id).readStatus == .unread)
        #expect(h.model.readingsOfSelected.map(\.text) == [text(noon(2026, 3, 1))])
    }

    @Test func confirmingWithTheTickGivesNoDay() {
        var draft = ReadingDraft(day: noon(2026, 5, 9))
        #expect(draft.chosen == noon(2026, 5, 9))
        draft.isUnknown = true
        #expect(draft.chosen == nil)
    }

    @Test func addingFromTheDraft() async throws {
        let h = try await Harness.demo()
        _ = try await h.select(title)
        var draft = ReadingDraft(day: noon(2026, 5, 9))
        await h.model.addReading(on: draft.chosen)
        #expect(h.model.readingsOfSelected.last?.text == text(noon(2026, 5, 9)))
        draft.isUnknown = true
        await h.model.addReading(on: draft.chosen)
        #expect(h.model.readingsOfSelected.last?.text == "Date unknown")
    }

    @Test func cancellingWritesNothing() async throws {
        let h = try await Harness.demo()
        let id = try await h.select(title)
        let before = try h.store().readings(forBook: id)
        _ = ReadingDraft(day: noon(2026, 5, 9))
        #expect(try h.store().readings(forBook: id) == before)
    }

    @Test func anUnknownLineCanBeGivenADate() async throws {
        let h = try await Harness.demo()
        let id = try h.id(title)
        let reading = try h.store().addReading(toBook: id, on: nil, basis: .byHand)
        _ = try await h.select(title)
        #expect(h.model.readingsOfSelected.first { $0.id == reading.id }?.date == nil)
        await h.model.changeReading(id: reading.id, to: noon(2026, 6, 6))
        #expect(h.model.readingsOfSelected.first { $0.id == reading.id }?.text == text(noon(2026, 6, 6)))
    }

    @Test func aReadingOfAnotherBookIsLeftAlone() async throws {
        let h = try await Harness.demo()
        let other = try h.id("Salt Road")
        let reading = try h.store().addReading(toBook: other, on: noon(2026, 3, 1), basis: .byHand)
        let before = try h.store().readings(forBook: other)
        _ = try await h.select(title)
        await h.model.changeReading(id: reading.id, to: noon(2026, 4, 4))
        await h.model.removeReading(id: reading.id)
        #expect(try h.store().readings(forBook: other) == before)
    }

    @Test func severalBooksShowNoList() async throws {
        let h = try await Harness.demo()
        _ = try await h.select([title, "Salt Road"])
        #expect(h.model.readingsOfSelected.isEmpty)
    }

    // MARK: Passport

    private func finished(_ detail: [String: String], basis: BookEvent.Basis = .byHand) -> PassportEvent? {
        let book = {
            var book = Book(metadata: BookMetadata(title: "T", authors: ["A"]))
            book.id = 7
            return book
        }()
        let event = BookEvent(
            bookId: 7, title: "T", kind: .finished, at: Date(timeIntervalSince1970: 864_000), basis: basis, detail: detail)
        return Passport.make(
            editions: [PassportEdition(book: book, files: [])], first: 7, events: [event], day: { _ in "a day" })?.history.first
    }

    @Test func thePassportDoesNotShowAMadeUpDay() throws {
        let line = try #require(finished([BookEvent.dateUnknownKey: "1"]))
        #expect(line.day.isEmpty)
        #expect(line.text == "Finished, date unknown")
    }

    @Test func aHandChangedDateDoesNotNameTheList() throws {
        let line = try #require(finished([BookEvent.listKey: "Goodreads"], basis: .byHand))
        #expect(line.note == "date as entered")
    }

    @Test func thePassportNamesTheList() throws {
        let line = try #require(finished([BookEvent.listKey: "Goodreads"], basis: .source))
        #expect(line.note == "date from Goodreads")
        #expect(line.text == "Finished" && line.day == "a day")
    }
}

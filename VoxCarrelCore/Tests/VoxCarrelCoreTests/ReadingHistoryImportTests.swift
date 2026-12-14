import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// A reading history brought in from Goodreads or StoryGraph: matched, filled, added, and
/// taken back whole by one undo.
@Suite struct ReadingHistoryImportTests {
    typealias F = LibraryFixture

    /// A day as the export reader gives it: at noon, in the calendar in use.
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    @discardableResult
    private func add(_ f: F, _ title: String, _ author: String, change: (inout Book) -> Void = { _ in }) throws -> Int64 {
        var book = Book(metadata: F.meta(title, author), folderPath: nil, needsAttention: false)
        book.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
        change(&book)
        return try #require(try f.store.insert(book, files: []).id)
    }

    private func bringIn(_ f: F, _ items: [ReadingHistoryItem], apply: Bool = true) throws -> ReadingHistoryReport {
        try f.service.bringInReadingHistory(items, from: .goodreads, apply: apply)
    }

    private func dune(rating: Int = 5) -> ReadingHistoryItem {
        ReadingHistoryItem(
            title: "Dune", authors: ["Frank Herbert"], shelf: .read, readOn: [day(2026, 1, 12)], rating: rating)
    }

    private func finishedLines(_ f: F, _ id: Int64) throws -> [BookEvent] {
        try f.store.events(forBook: id).filter { $0.kind == .finished }
    }

    @Test func aDryRunWritesNothing() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        let eventsBefore = try f.store.events(forBook: id)
        let report = try bringIn(f, [dune(), ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .read)], apply: false)
        #expect(report.matched.map(\.title) == ["Dune"])
        #expect(report.notInLibrary.map(\.title) == ["Kim"])
        #expect(try f.store.books().count == 1)
        #expect(try f.store.book(id: id)?.rating == 0)
        #expect(try f.store.events(forBook: id) == eventsBefore)
        #expect(try f.store.lastBatch() == nil)
    }

    @Test func aMatchedBookGainsItsReadingAndRating() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        try bringIn(f, [dune()])
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .finished)
        #expect(book.dateFinished == day(2026, 1, 12))
        #expect(book.rating == 5)
        let readings = try f.store.readings(forBook: id)
        #expect(readings.count == 1)
        #expect(readings.first?.basis == .source)
        #expect(readings.first?.list == "Goodreads")
    }

    @Test func aRatingAlreadySetIsKept() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert") { $0.rating = 3 }
        try bringIn(f, [dune(rating: 5)])
        #expect(try f.store.book(id: id)?.rating == 3)
    }

    @Test func aKnownDateAlreadySetIsKept() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        let mine = try f.store.addReading(toBook: id, on: day(2026, 1, 10), basis: .byHand)
        try bringIn(f, [dune()])
        let readings = try f.store.readings(forBook: id)
        #expect(readings.count == 2)
        #expect(readings.first == mine)
        #expect(readings.last?.finished == day(2026, 1, 12))
    }

    @Test func exactlyOneLinePerReading() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        try bringIn(f, [dune()])
        let lines = try finishedLines(f, id)
        #expect(lines.count == 1)
        #expect(lines.first?.basis == .source)
    }

    @Test func aBookNotInTheLibraryIsListedAndLeft() throws {
        let f = try F()
        let report = try bringIn(f, [dune()])
        #expect(report.notInLibrary == [.init(title: "Dune", authors: ["Frank Herbert"], note: "")])
        #expect(report.matched.isEmpty && report.nothingNew == 0)
        #expect(report.changesNothing)
        #expect(try f.store.books().isEmpty)
        #expect(try f.store.lastBatch() == nil)
    }

    @Test func aWantedRowWithNoBookIsListedAndLeft() throws {
        let f = try F()
        let report = try bringIn(f, [ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .wanted)])
        #expect(report.notInLibrary.map(\.title) == ["Kim"])
        #expect(report.changesNothing)
        #expect(try f.store.books().isEmpty)
    }

    private func wanted(_ title: String, _ author: String, rating: Int = 0) -> ReadingHistoryItem {
        ReadingHistoryItem(title: title, authors: [author], shelf: .wanted, rating: rating)
    }

    @Test func aWantedBookTheLibraryHasGoesToTheEndOfUpNext() throws {
        let f = try F()
        let first = try add(f, "Emma", "Jane Austen")
        let id = try add(f, "Kim", "Rudyard Kipling")
        try f.service.addToUpNext([first])
        let before = try f.store.book(id: id)

        let dryRun = try bringIn(f, [wanted("Kim", "Rudyard Kipling", rating: 4)], apply: false)
        #expect(dryRun.matched.map(\.note) == ["Adds to Up Next"])
        #expect(try f.store.upNextIds() == [first])

        let report = try bringIn(f, [wanted("Kim", "Rudyard Kipling", rating: 4)])
        #expect(report.matched.map(\.title) == ["Kim"])
        #expect(try f.store.upNextIds() == [first, id])
        #expect(try f.store.book(id: id) == before, "the book itself is left as it is, rating too")
    }

    @Test func aWantedBookAlreadyInUpNextIsAlreadyHere() throws {
        let f = try F()
        let id = try add(f, "Kim", "Rudyard Kipling")
        try f.service.addToUpNext([id])
        let report = try bringIn(f, [wanted("Kim", "Rudyard Kipling")])
        #expect(report.nothingNew == 1)
        #expect(report.changesNothing)
        #expect(try f.store.lastBatch() == nil)
        #expect(try f.store.upNextIds() == [id])
    }

    @Test func aWantedBookThatIsReadOrBeingReadIsNotQueued() throws {
        let f = try F()
        try add(f, "Kim", "Rudyard Kipling") { $0.readStatus = .finished }
        try add(f, "Emma", "Jane Austen") { $0.readStatus = .inProgress }
        let report = try bringIn(f, [wanted("Kim", "Rudyard Kipling"), wanted("Emma", "Jane Austen")])
        #expect(report.nothingNew == 2)
        #expect(report.changesNothing)
        #expect(try f.store.upNextIds().isEmpty)
    }

    @Test func aBookReadAndWantedAgainIsNotQueued() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        try bringIn(f, [dune(), wanted("Dune", "Frank Herbert")])
        #expect(try f.store.book(id: id)?.readStatus == .finished)
        #expect(try f.store.upNextIds().isEmpty)
    }

    @Test func undoTakesTheWantedBooksOutOfUpNextAgain() throws {
        let f = try F()
        let kept = try add(f, "Emma", "Jane Austen")
        let id = try add(f, "Kim", "Rudyard Kipling")
        try add(f, "Dune", "Frank Herbert")
        try f.service.addToUpNext([kept])
        try bringIn(f, [wanted("Kim", "Rudyard Kipling"), dune()])
        #expect(try f.store.upNextIds() == [kept, id])
        #expect(try f.service.undoLast() == "Bring in reading history")
        #expect(try f.store.upNextIds() == [kept], "what was in Up Next before stays")
    }

    @Test func onlyUpNextChangingIsStillOneOperationToUndo() throws {
        let f = try F()
        let id = try add(f, "Kim", "Rudyard Kipling")
        try bringIn(f, [wanted("Kim", "Rudyard Kipling")])
        #expect(try f.store.upNextIds() == [id])
        #expect(try f.service.undoLast() == "Bring in reading history")
        #expect(try f.store.upNextIds().isEmpty)
    }

    @Test func readThreeTimesOneDate() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        try bringIn(f, [ReadingHistoryItem(
            title: "Dune", authors: ["Frank Herbert"], shelf: .read, readOn: [day(2026, 1, 12)], timesRead: 3)])
        let readings = try f.store.readings(forBook: id)
        #expect(readings.count == 3)
        #expect(readings.filter { $0.finished == nil }.count == 2)
    }

    private func stopped(_ title: String, _ author: String, readOn: [Date] = [], started: Date? = nil) -> ReadingHistoryItem {
        ReadingHistoryItem(title: title, authors: [author], shelf: .didNotFinish, readOn: readOn, started: started)
    }

    private func stopLine(_ f: F, _ id: Int64) throws -> BookEvent? {
        try f.store.events(forBook: id).first { $0.kind == .didNotFinish }
    }

    @Test func aDidNotFinishRowForABookNotHereIsListedAsNotInTheLibrary() throws {
        let f = try F()
        let report = try bringIn(f, [stopped("Kim", "Rudyard Kipling")])
        #expect(report.notInLibrary.map(\.title) == ["Kim"])
        #expect(try f.store.books().isEmpty)
    }

    @Test func aDidNotFinishRowMarksAnUnreadBook() throws {
        let f = try F()
        let id = try add(f, "Kim", "Rudyard Kipling")
        let report = try bringIn(f, [stopped("Kim", "Rudyard Kipling", readOn: [day(2025, 3, 1)])])
        #expect(report.matched.map(\.note) == ["Did not finish"])
        #expect(try f.store.book(id: id)?.readStatus == .didNotFinish)
        let line = try #require(try stopLine(f, id))
        #expect(line.at == day(2025, 3, 1) && !line.dateIsUnknown && line.basis == .source)
    }

    @Test func aDidNotFinishRowMarksAnInProgressBookOnTheDayItStartedWhenThatIsAllItSays() throws {
        let f = try F()
        let id = try add(f, "Kim", "Rudyard Kipling") { $0.readStatus = .inProgress }
        try bringIn(f, [stopped("Kim", "Rudyard Kipling", started: day(2024, 6, 2))])
        #expect(try f.store.book(id: id)?.readStatus == .didNotFinish)
        #expect(try stopLine(f, id)?.at == day(2024, 6, 2))
    }

    @Test func aDidNotFinishRowWithNoDateIsOfUnknownDate() throws {
        let f = try F()
        let id = try add(f, "Kim", "Rudyard Kipling")
        try bringIn(f, [stopped("Kim", "Rudyard Kipling")])
        #expect(try stopLine(f, id)?.dateIsUnknown == true)
    }

    @Test func aDidNotFinishRowLeavesAFinishedBook() throws {
        let f = try F()
        let id = try add(f, "Kim", "Rudyard Kipling") { $0.readStatus = .finished }
        let report = try bringIn(f, [stopped("Kim", "Rudyard Kipling")])
        #expect(report.nothingNew == 1 && report.changesNothing)
        #expect(try f.store.book(id: id)?.readStatus == .finished)
    }

    @Test func aDidNotFinishRowTakesTheBookOutOfUpNextAndUndoPutsItBack() throws {
        let f = try F()
        let other = try add(f, "Emma", "Jane Austen")
        let id = try add(f, "Kim", "Rudyard Kipling")
        try f.service.addToUpNext([id, other])
        try bringIn(f, [stopped("Kim", "Rudyard Kipling")])
        #expect(try f.store.upNextIds() == [other])
        _ = try f.service.undoLast()
        #expect(try f.store.book(id: id)?.readStatus == .unread)
        #expect(Set(try f.store.upNextIds()) == [id, other])
        #expect(try stopLine(f, id) == nil)
    }

    @Test func aReadRowFinishesADidNotFinishBook() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert") { $0.readStatus = .didNotFinish }
        try bringIn(f, [dune()])
        #expect(try f.store.book(id: id)?.readStatus == .finished)
    }

    @Test func bringingItInTwiceAddsNothing() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        for (title, author) in [("Kim", "Rudyard Kipling"), ("Emma", "Jane Austen"), ("Ulysses", "James Joyce")] {
            try add(f, title, author)
        }
        let items = [
            dune(),
            ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .read, timesRead: 2),
            ReadingHistoryItem(title: "Emma", authors: ["Jane Austen"], shelf: .wanted),
            ReadingHistoryItem(title: "Ulysses", authors: ["James Joyce"], shelf: .reading),
        ]
        let first = try bringIn(f, items)
        #expect(!first.changesNothing)
        let books = try f.store.books().count
        let readings = try f.store.allReadings().count
        let second = try bringIn(f, items)
        #expect(second.changesNothing)
        #expect(second.nothingNew == items.count)
        #expect(try f.store.books().count == books)
        #expect(try f.store.allReadings().count == readings)
        #expect(try f.store.readings(forBook: id).count == 1)
    }

    @Test func aTitleThatFitsTwoBooksIsLeft() throws {
        let f = try F()
        let one = try add(f, "Kim", "Rudyard Kipling")
        let two = try add(f, "Kim", "Rudyard Kipling") { $0.externalCopies = [ExternalCopy(kind: .audible, form: .audio)] }
        let before = try [f.store.book(id: one), f.store.book(id: two)]
        let report = try bringIn(f, [ReadingHistoryItem(
            title: "Kim", authors: ["Rudyard Kipling"], shelf: .read, readOn: [day(2026, 1, 12)], rating: 4)])
        #expect(report.notMatched.map(\.title) == ["Kim"])
        #expect(report.matched.isEmpty && report.notInLibrary.isEmpty)
        #expect(try [f.store.book(id: one), f.store.book(id: two)] == before)
        #expect(try f.store.allReadings().isEmpty)
        #expect(try f.store.books().count == 2)
    }

    @Test func undoTakesAllOfItBack() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        let eventsBefore = try f.store.events(forBook: id)
        try bringIn(f, [
            dune(),
            ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .read, readOn: [day(2025, 5, 1)]),
            ReadingHistoryItem(title: "Emma", authors: ["Jane Austen"], shelf: .wanted),
        ])
        #expect(try f.service.undoLabel() == "Bring in reading history")
        #expect(try f.service.undoLast() == "Bring in reading history")
        #expect(try f.store.books().map(\.id) == [id])
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .unread)
        #expect(book.dateFinished == nil && book.dateStarted == nil)
        #expect(book.rating == 0)
        #expect(try f.store.readings(forBook: id).isEmpty)
        #expect(try f.store.events(forBook: id) == eventsBefore)
        #expect(try f.store.allReadings().isEmpty)
    }

    @Test func undoOfAnotherOperationStillLeavesReadingAlone() throws {
        let f = try F()
        let id = try f.importNew([try f.makeM4B("a.m4b", tags: F.meta("Dune", "Frank Herbert"))], F.meta("Dune", "Frank Herbert"))
        let result = try f.service.importItems([
            ImportItem(
                candidate: f.candidate([try f.makeEPUB("b.epub")], F.meta("Dune", "Frank Herbert")),
                target: .existing(bookId: id))
        ])
        _ = try f.importedId(try #require(result.outcomes.first))
        #expect(try f.snapshot().restoresReading == false)
        var book = try #require(try f.store.book(id: id))
        book.setReadStatus(.finished, on: day(2026, 1, 12))
        try f.store.update(book)
        try f.service.undoLast()
        let after = try #require(try f.store.book(id: id))
        #expect(after.readStatus == .finished)
        #expect(after.dateFinished == day(2026, 1, 12))
    }

    @Test func aBookBeingReadStaysBeingRead() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert") { $0.setReadStatus(.inProgress, on: day(2026, 2, 1)) }
        try bringIn(f, [ReadingHistoryItem(
            title: "Dune", authors: ["Frank Herbert"], shelf: .read, readOn: [day(2025, 6, 1)])])
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .inProgress)
        #expect(book.dateStarted == day(2026, 2, 1))
        #expect(book.dateFinished == day(2025, 6, 1))
        #expect(try f.store.readings(forBook: id).map(\.finished) == [day(2025, 6, 1)])
    }

    @Test func aFinishedBookKeepsItsLatestDate() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert") { $0.setReadStatus(.finished, on: day(2026, 3, 1)) }
        try bringIn(f, [
            ReadingHistoryItem(title: "Dune", authors: ["Frank Herbert"], shelf: .read, readOn: [day(2025, 1, 5)]),
            ReadingHistoryItem(title: "Dune", authors: ["Frank Herbert"], shelf: .read, readOn: [day(2026, 6, 1)]),
        ])
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .finished)
        #expect(book.dateFinished == day(2026, 6, 1))
        #expect(try f.store.readings(forBook: id).map(\.finished) == [day(2025, 1, 5), day(2026, 3, 1), day(2026, 6, 1)])
    }

    @Test func twoRowsForOneBookNotInTheLibraryAreListedOnce() throws {
        let f = try F()
        let report = try bringIn(f, [
            ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .read, readOn: [day(2025, 1, 5)]),
            ReadingHistoryItem(title: "Kim", authors: ["Rudyard Kipling"], shelf: .wanted),
        ])
        #expect(report.notInLibrary.map(\.title) == ["Kim"])
        #expect(try f.store.books().isEmpty)
    }

    @Test func aLooseMatchIsLeft() throws {
        let f = try F()
        let id = try add(f, "Kim", "Rudyard Kipling")
        let before = try f.store.book(id: id)
        let report = try bringIn(f, [ReadingHistoryItem(
            title: "Kim: A Novel of India", authors: ["Rudyard Kipling"], shelf: .read, readOn: [day(2026, 1, 12)])])
        #expect(report.notMatched.map(\.title) == ["Kim: A Novel of India"])
        #expect(report.notInLibrary.isEmpty && report.matched.isEmpty)
        #expect(try f.store.book(id: id) == before)
        #expect(try f.store.books().count == 1)
    }

    @Test func aMatchedBooksFilesKeepTheirIds() throws {
        let f = try F()
        let id = try f.importNew(
            [try f.makeMP3Parts(folder: "dune", tags: F.meta("Dune", "Frank Herbert"))].flatMap { $0 },
            F.meta("Dune", "Frank Herbert"))
        let ids = try f.store.files(bookId: id).map(\.id)
        #expect(ids.count == 2)
        try bringIn(f, [dune()])
        #expect(try f.store.book(id: id)?.rating == 5)
        #expect(try f.store.files(bookId: id).map(\.id) == ids)
        try f.service.undoLast()
        #expect(try f.store.book(id: id)?.rating == 0)
        #expect(try f.store.files(bookId: id).map(\.id) == ids)
    }

    // MARK: A reading the book has, of unknown date or on a crowded day

    @Test func anUnknownDateTakesTheExportsDate() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        let unknown = try f.store.addReading(toBook: id, on: nil, basis: .recovered)
        let report = try bringIn(f, [dune()])
        #expect(report.matched.first?.note == "Adds the date of a reading and a rating")
        let readings = try f.store.readings(forBook: id)
        #expect(readings.count == 1)
        #expect(readings.first?.id == unknown.id)
        #expect(readings.first?.finished == day(2026, 1, 12))
        #expect(readings.first?.basis == .source && readings.first?.list == "Goodreads")
        #expect(try f.store.book(id: id)?.dateFinished == day(2026, 1, 12))
        // And a second time changes nothing.
        #expect(try bringIn(f, [dune()]).changesNothing)
        #expect(try f.store.readings(forBook: id).count == 1)
    }

    /// Six books marked finished on one day, as a person does who marks a shelf read in one go.
    private func crowdedShelf(_ f: F) throws -> [Int64] {
        try (1...6).map { n in
            let id = try add(f, "Book \(n)", "Ann Author")
            try f.store.addReading(toBook: id, on: day(2026, 12, 2), basis: .recovered)
            return id
        }
    }

    private func export(_ n: Int) -> ReadingHistoryItem {
        ReadingHistoryItem(title: "Book \(n)", authors: ["Ann Author"], shelf: .read, readOn: [day(2020 + n, 3, n)])
    }

    @Test func aReadingOnACrowdedDayTakesTheExportsDate() throws {
        let f = try F()
        let ids = try crowdedShelf(f)
        try bringIn(f, (1...6).map(export))
        for (n, id) in zip(1..., ids) {
            let readings = try f.store.readings(forBook: id)
            #expect(readings.map(\.finished) == [day(2020 + n, 3, n)])
            #expect(try f.store.book(id: id)?.dateFinished == day(2020 + n, 3, n))
        }
        #expect(try f.store.allReadings().count == 6)
    }

    @Test func undoPutsBackTheDateAndBasisAReadingHad() throws {
        let f = try F()
        let ids = try crowdedShelf(f)
        let other = try add(f, "Dune", "Frank Herbert")
        let unknown = try f.store.addReading(toBook: other, on: nil, basis: .byHand)
        let linesBefore = try (ids + [other]).map { try f.store.events(forBook: $0) }
        let booksBefore = try (ids + [other]).map { try f.store.book(id: $0) }
        try bringIn(f, (1...6).map(export) + [dune()])
        #expect(try f.store.readings(forBook: other).first?.finished == day(2026, 1, 12))
        try f.service.undoLast()
        #expect(try (ids + [other]).map { try f.store.events(forBook: $0) } == linesBefore)
        #expect(try (ids + [other]).map { try f.store.book(id: $0) } == booksBefore)
        let back = try #require(try f.store.readings(forBook: other).first)
        #expect(back.id == unknown.id && back.finished == nil && back.basis == .byHand)
        #expect(try f.store.readings(forBook: ids[0]).first?.basis == .recovered)
    }

    @Test func aLoneReadingOnAnotherDayStaysAndASecondIsAdded() throws {
        let f = try F()
        let id = try add(f, "Dune", "Frank Herbert")
        let mine = try f.store.addReading(toBook: id, on: day(2025, 7, 1), basis: .recovered)
        let report = try bringIn(f, [dune(rating: 0)])
        #expect(report.matched.first?.note == "Adds a second reading")
        let readings = try f.store.readings(forBook: id)
        #expect(readings.map(\.finished) == [day(2025, 7, 1), day(2026, 1, 12)])
        #expect(readings.first == mine)
    }

    @Test func aReadingOnTheSameCrowdedDayIsNeitherAddedNorMoved() throws {
        let f = try F()
        let ids = try crowdedShelf(f)
        let item = ReadingHistoryItem(
            title: "Book 1", authors: ["Ann Author"], shelf: .read, readOn: [day(2026, 12, 2), day(2019, 5, 5)])
        try bringIn(f, [item])
        // The crowded day is that book's own; the other day of the export is a reading of its own.
        #expect(try f.store.readings(forBook: ids[0]).map(\.finished) == [day(2019, 5, 5), day(2026, 12, 2)])
    }

    // MARK: Rows on a shelf of the person's own

    @Test func aRowOnAShelfOfThePersonsOwnIsLeftOutByTitle() throws {
        let text = """
            Book Id,Title,Author,Exclusive Shelf,Date Read
            1,Kim,Rudyard Kipling,favourites-2024,2024/01/01
            2,Dune,Frank Herbert,read,2026/01/12
            """
        let read = try ReadingHistoryFile.items(in: Data(text.utf8))
        #expect(read.unreadable.isEmpty)
        #expect(read.items.map(\.shelf) == [.unknown, .read])
        let f = try F()
        try add(f, "Dune", "Frank Herbert")
        let report = try f.service.bringInReadingHistory(read.items, from: read.source, apply: true)
        #expect(report.skipped == [.init(title: "Kim", authors: ["Rudyard Kipling"], note: "On a shelf VoxCarrel does not know")])
        #expect(report.matched.map(\.title) == ["Dune"])
        #expect(report.notInLibrary.isEmpty)
    }

    // MARK: A large library

    @Test func aLargeLibraryIsMatchedQuickly() throws {
        let f = try F()
        try f.store.dbQueue.write { db in
            for n in 0..<10_000 {
                var meta = F.meta("Title Number \(n)", "Author \(n % 900)")
                if n % 4 == 0 { meta.isbn = String(format: "978%010d", n) }
                var book = Book(metadata: meta, folderPath: nil, needsAttention: false)
                book.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
                try book.insert(db)
            }
        }
        let items = (0..<1_000).map { n -> ReadingHistoryItem in
            switch n % 4 {
            case 0:
                // By ISBN, under another spelling of the title.
                return ReadingHistoryItem(
                    title: "Another Title \(n)", authors: ["Someone"], isbn: String(format: "978%010d", n * 8),
                    shelf: .read, readOn: [day(2025, 1, 1 + n % 28)], rating: 4)
            case 1, 2:
                return ReadingHistoryItem(
                    title: "Title Number \(n * 9)", authors: ["Author \(n * 9 % 900)"], shelf: .read,
                    readOn: [day(2024, 1 + n % 12, 1 + n % 28)])
            default:
                return ReadingHistoryItem(title: "A New Book \(n)", authors: ["New Author"], shelf: .wanted)
            }
        }
        let clock = ContinuousClock()
        var planned = ReadingHistoryReport()
        let plan = try clock.measure { planned = try bringIn(f, items, apply: false) }
        #expect(planned.matched.count == 750)
        #expect(planned.notInLibrary.count == 250)
        var applied = ReadingHistoryReport()
        let apply = try clock.measure { applied = try bringIn(f, items, apply: true) }
        #expect(applied == planned)
        print("Reading history, 10,000 books and 1,000 rows: plan \(plan), apply \(apply)")
        #expect(plan < .seconds(5))
        #expect(apply < .seconds(5))
    }

    /// The owner marks a crowded day unknown, then dates one reading by hand and brings
    /// in an export that dates another: Put Back restores only those still unknown.
    @Test func putBackLeavesTheDatesGivenSinceAlone() throws {
        let f = try F()
        let ids = try crowdedShelf(f)
        let crowded = day(2026, 12, 2)
        let lines = try ids.map { try #require(try f.store.readings(forBook: $0).first) }
        let kept = Dictionary(uniqueKeysWithValues: lines.map { ($0.id, crowded) })
        try f.store.setDateUnknown(true, forReadings: lines.map(\.id))
        try f.store.changeReading(id: lines[0].id, to: day(2025, 6, 6))
        _ = try bringIn(f, [ReadingHistoryItem(
            title: "Book 2", authors: ["Ann Author"], shelf: .read, readOn: [day(2026, 1, 12)], rating: 0)])
        #expect(try f.store.readings(forBook: ids[1]).map(\.finished) == [day(2026, 1, 12)])
        try f.store.setDateUnknown(false, forReadings: lines.map(\.id), restoring: kept)
        #expect(try f.store.readings(forBook: ids[0]).map(\.finished) == [day(2025, 6, 6)])
        let imported = try #require(try f.store.readings(forBook: ids[1]).first)
        #expect(imported.finished == day(2026, 1, 12) && imported.basis == .source)
        for id in ids[2...] {
            #expect(try f.store.readings(forBook: id).map(\.finished) == [crowded])
        }
    }
}

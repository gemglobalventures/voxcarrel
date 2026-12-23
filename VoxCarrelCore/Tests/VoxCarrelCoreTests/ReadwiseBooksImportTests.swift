import Foundation
import Testing
import VoxCarrelFixtures

@testable import VoxCarrelCore

/// Bringing in what was read in Readwise Books: matched, filled where empty, its sessions
/// beside it, and taken back whole by one undo.
@Suite struct ReadwiseBooksImportTests {
    typealias F = LibraryFixture

    /// A moment in the evening of a day, in the calendar in use.
    private func evening(_ m: Int, _ d: Int, year: Int = 2026) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: m, day: d, hour: 20))!
    }

    @discardableResult
    private func add(_ f: F, _ title: String, _ author: String, change: (inout Book) -> Void = { _ in }) throws -> Int64 {
        var book = Book(metadata: F.meta(title, author), folderPath: nil, needsAttention: false)
        book.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
        change(&book)
        return try #require(try f.store.insert(book, files: []).id)
    }

    private func walden(
        _ id: String = "1", shelf: String = "finished", finished: Date? = nil, rating: Double? = nil
    ) -> ReadwiseBook {
        ReadwiseBook(id: id, title: "Walden", authors: ["Henry David Thoreau"], shelf: shelf, finished: finished, rating: rating)
    }

    private func sessions(_ count: Int, of book: String, from: Int = 1, minutes: Int = 30) -> [ReadwiseBookSession] {
        (0..<count).map { index in
            let start = evening(11, 1).addingTimeInterval(Double(index) * 3600)
            return ReadwiseBookSession(
                id: "\(book)-\(from + index)", bookId: book, start: start, end: start.addingTimeInterval(Double(minutes) * 60))
        }
    }

    @discardableResult
    private func bringIn(
        _ f: F, _ books: [ReadwiseBook], _ sessions: [ReadwiseBookSession] = [], answers: [String: Int64?] = [:], apply: Bool = true
    ) throws -> ReadwiseBooksReport {
        try f.service.bringInReadwiseBooks(ReadwiseBooksRead(books: books, sessions: sessions), answers: answers, apply: apply)
    }

    // MARK: As drawn

    @Test func theReviewSaysWhatTheDrawingSays() throws {
        let f = try F()
        try add(f, "Walden", "Henry David Thoreau")
        try add(f, "The Moonstone", "Wilkie Collins") { $0.setReadStatus(.finished, on: evening(12, 2)); $0.rating = 4 }
        try add(f, "The Riddle of the Sands", "Erskine Childers")
        try add(f, "Lord Jim", "Joseph Conrad")
        try add(f, "Kim", "Rudyard Kipling")
        try add(f, "The Thirty-Nine Steps", "John Buchan")
        try add(f, "The Thirty-Nine Steps", "John Buchan")
        let report = try bringIn(
            f,
            [
                walden("1", finished: evening(12, 14), rating: 4),
                ReadwiseBook(id: "2", title: "The Moonstone", authors: ["Wilkie Collins"], shelf: "finished", finished: evening(12, 3)),
                ReadwiseBook(id: "3", title: "The Riddle of the Sands", authors: ["Erskine Childers"], shelf: "currently_reading"),
                ReadwiseBook(id: "4", title: "Lord Jim", authors: ["Joseph Conrad"], shelf: "did_not_finish"),
                ReadwiseBook(id: "5", title: "Kim", authors: ["Rudyard Kipling"], shelf: "want_to_read"),
                ReadwiseBook(id: "6", title: "The Thirty-Nine Steps", authors: ["John Buchan"], shelf: "finished"),
                ReadwiseBook(id: "7", title: "Emma", authors: ["Jane Austen"], shelf: "finished"),
            ],
            sessions(6, of: "1") + sessions(11, of: "2") + sessions(9, of: "3") + sessions(2, of: "4") + sessions(4, of: "6"),
            apply: false)
        let day = { (date: Date) in ReadwiseBooksReport.dayText(date) }
        #expect(report.matched.map(\.note) == [
            "Adds a reading finished \(day(evening(12, 14))), a rating and 6 sessions",
            "Adds 11 sessions. Finished \(day(evening(12, 2))) here, \(day(evening(12, 3))) there: kept as one reading, with your date",
            "Adds being read and 9 sessions",
            "Did not finish; adds 2 sessions",
            "Adds to Up Next",
        ])
        #expect(report.toChoose.map(\.note) == ["Fits two books you have. 4 sessions waiting"])
        #expect(report.toChoose.first?.candidates.count == 2 && report.toChoose.first?.readwiseId == "6")
        #expect(report.notInLibrary.map(\.title) == ["Emma"])
        #expect(report.books == 7 && report.sessions == 32)
        // Only looked at: nothing is changed.
        #expect(try f.store.readingSessions().isEmpty && f.store.lastBatch() == nil)
    }

    // MARK: One reading, not two

    @Test func aFinishThreeDaysAwayIsTheSameReadingAndFourIsAnother() throws {
        for (day, readings) in [(5, 1), (6, 2)] {
            let f = try F()
            let id = try add(f, "Walden", "Henry David Thoreau") { $0.setReadStatus(.finished, on: evening(12, 2)) }
            try bringIn(f, [walden(finished: evening(12, day))])
            #expect(try f.store.readings(forBook: id).count == readings)
            #expect(try f.store.readings(forBook: id).first?.finished == evening(12, 2))
        }
    }

    @Test func aFileOfGoodreadsStillNeedsTheSameDay() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau") { $0.setReadStatus(.finished, on: evening(12, 2)) }
        let item = ReadingHistoryItem(title: "Walden", authors: ["Henry David Thoreau"], shelf: .read, readOn: [evening(12, 3)])
        try f.service.bringInReadingHistory([item], from: .goodreads, apply: true)
        #expect(try f.store.readings(forBook: id).count == 2)
    }

    @Test func twoEntriesOfOneBookFinishedTogetherAreOneReading() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        let report = try bringIn(
            f, [walden("1", finished: evening(12, 2)), walden("2", finished: evening(12, 3))],
            sessions(2, of: "1") + sessions(3, of: "2"))
        #expect(report.matched.count == 1)
        #expect(try f.store.readings(forBook: id).count == 1)
        #expect(try f.store.readingSessions(forBook: id).count == 5)
    }

    @Test func aDateUnknownHereTakesTheDateFromReadwise() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        try f.store.addReading(toBook: id, on: nil, basis: .byHand)
        try bringIn(f, [walden(finished: evening(12, 2))])
        let days = try f.store.readings(forBook: id).map { $0.finished.map { Calendar.current.isDate($0, inSameDayAs: evening(12, 2)) } }
        #expect(days == [true])
    }

    @Test func aDateWithNoTimeIsThatDateEverywhere() throws {
        // Midnight in London, the evening before in New York.
        let midnight = try #require(ISO8601DateFormatter().date(from: "2026-12-02T00:00:00Z"))
        for zone in ["America/New_York", "Asia/Tokyo", "Europe/London"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: zone))
            let day = LibraryService.readwiseDay(midnight, in: calendar)
            #expect(calendar.dateComponents([.month, .day, .hour], from: day) == DateComponents(month: 12, day: 2, hour: 12))
        }
    }

    // MARK: What is there stays

    @Test func ratingsAreRoundedAndNeverReplaced() throws {
        for (theirs, here, after) in [(3.5, 0, 4), (4.25, 0, 4), (0.25, 0, 1), (5.0, 2, 2)] {
            let f = try F()
            let id = try add(f, "Walden", "Henry David Thoreau") { $0.rating = here }
            try bringIn(f, [walden(finished: evening(12, 2), rating: theirs)])
            #expect(try f.store.book(id: id)?.rating == after)
        }
    }

    @Test func pausedBringsItsSessionsAndOtherShelvesNothing() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        try bringIn(f, [walden(shelf: "paused")], sessions(2, of: "1"))
        #expect(try f.store.book(id: id)?.readStatus == .unread)
        #expect(try f.store.readingSessions(forBook: id).count == 2)
        for shelf in ["interested", "unsorted", "deleted", "something_new"] {
            let g = try F()
            try add(g, "Walden", "Henry David Thoreau")
            let report = try bringIn(g, [walden(shelf: shelf, rating: 5)], sessions(2, of: "1"))
            #expect(report.changesNothing && report.leftOut.count == (shelf == "deleted" ? 0 : 1))
        }
    }

    // MARK: Sessions

    @Test func bringingInTwiceAddsNothing() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        // A start with more of a fraction than the catalogue keeps.
        let odd = ReadwiseBookSession(
            id: "x", bookId: "1", start: evening(12, 1).addingTimeInterval(0.123456), end: evening(12, 1).addingTimeInterval(60.654321))
        let books = [walden(finished: evening(12, 2), rating: 4)], all = sessions(3, of: "1") + [odd]
        try bringIn(f, books, all)
        let again = try bringIn(f, books, all)
        #expect(again.changesNothing && again.nothingNew == 1)
        #expect(try f.store.readingSessions(forBook: id).count == 4 && f.store.readings(forBook: id).count == 1)
    }

    @Test func aSessionStillGoingOnWaits() throws {
        let f = try F()
        try add(f, "Walden", "Henry David Thoreau")
        let running = ReadwiseBookSession(id: "9", bookId: "1", start: evening(12, 1), end: nil)
        #expect(try bringIn(f, [walden(shelf: "paused")], [running]).changesNothing)
    }

    @Test func aSessionChangedThereIsChangedAndOneDeletedGoes() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        let book = walden(shelf: "paused")
        try bringIn(f, [book], sessions(3, of: "1"))
        let before = try f.store.readingSessions()
        var theirs = sessions(3, of: "1")
        theirs[0].paused = 600
        theirs[1].isDeleted = true
        let report = try bringIn(f, [book], theirs)
        #expect(report.matched.map(\.note) == ["Updates 1 session and removes 1 deleted in Readwise"])
        #expect(try f.store.readingSessions(forBook: id).map(\.seconds) == [1200, 1800])
        _ = try f.service.undoLast()
        #expect(try f.store.readingSessions() == before)
    }

    @Test func aSessionDeletedThereThatWasNeverHereSaysNothing() throws {
        let f = try F()
        try add(f, "Walden", "Henry David Thoreau")
        var gone = sessions(1, of: "1")
        gone[0].isDeleted = true
        #expect(try bringIn(f, [walden(shelf: "paused")], gone).changesNothing)
    }

    @Test func afterAMergeNothingIsAddedAgain() throws {
        let f = try F()
        let one = try add(f, "Walden", "Henry David Thoreau")
        let other = try add(f, "Something Else", "Henry David Thoreau")
        let books = [walden(finished: evening(12, 2))]
        try bringIn(f, books, sessions(3, of: "1"))
        _ = try f.service.mergeBooks([other, one], keep: other, roles: [:])
        // The kept book has another title: what was brought in before still says which it is.
        let again = try bringIn(f, books, sessions(3, of: "1"))
        #expect(again.changesNothing && again.notInLibrary.isEmpty)
        #expect(try f.store.readingSessions(forBook: other).count == 3)
    }

    @Test func undoTakesBackAllOfIt() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        let kim = try add(f, "Kim", "Rudyard Kipling")
        try bringIn(
            f,
            [walden(finished: evening(12, 2), rating: 4), ReadwiseBook(id: "5", title: "Kim", authors: ["Rudyard Kipling"], shelf: "want_to_read")],
            sessions(3, of: "1"))
        #expect(try f.store.upNextIds() == [kim])
        _ = try f.service.undoLast()
        let book = try #require(try f.store.book(id: id))
        #expect(book.readStatus == .unread && book.rating == 0 && book.dateFinished == nil)
        #expect(try f.store.readings(forBook: id).isEmpty && f.store.readingSessions().isEmpty && f.store.upNextIds().isEmpty)
    }

    // MARK: Which book is it

    private func twoSteps(_ f: F) throws -> (Int64, Int64) {
        (try add(f, "The Thirty-Nine Steps", "John Buchan"), try add(f, "The Thirty-Nine Steps", "John Buchan"))
    }

    private var steps: ReadwiseBook {
        ReadwiseBook(id: "6", title: "The Thirty-Nine Steps", authors: ["John Buchan"], shelf: "finished", finished: evening(12, 2))
    }

    @Test func anAnswerIsUsedAndRemembered() throws {
        let f = try F()
        let (_, second) = try twoSteps(f)
        #expect(try bringIn(f, [steps], apply: false).toChoose.count == 1)
        let report = try bringIn(f, [steps], sessions(1, of: "6"), answers: ["6": second])
        #expect(report.matched.count == 1 && report.toChoose.isEmpty)
        #expect(try f.store.readings(forBook: second).count == 1)
        let again = try bringIn(f, [steps], sessions(2, of: "6"))
        #expect(again.toChoose.isEmpty && again.matched.count == 1)
    }

    @Test func leavingItOutIsRememberedAndCanBeChanged() throws {
        let f = try F()
        let (first, _) = try twoSteps(f)
        let out = try bringIn(f, [steps], answers: ["6": nil])
        #expect(!out.changesNothing && out.toChoose.isEmpty && out.matched.isEmpty)
        let again = try bringIn(f, [steps])
        #expect(again.changesNothing && again.answeredOut.map(\.readwiseId) == ["6"] && again.answeredOut.first?.candidates.count == 2)
        try bringIn(f, [steps], answers: ["6": first])
        #expect(try f.store.readings(forBook: first).count == 1)
    }

    @Test func anAnswerGoesWithUndoAndOneForABookThatHasGoneIsAskedAgain() throws {
        let f = try F()
        let (first, second) = try twoSteps(f)
        try bringIn(f, [steps], answers: ["6": second])
        _ = try f.service.undoLast()
        #expect(try bringIn(f, [steps], apply: false).toChoose.count == 1)
        try bringIn(f, [steps], answers: ["6": second])
        try f.store.dbQueue.write { db in _ = try Book.deleteOne(db, key: second) }
        // One book is left that fits, so it is that one.
        #expect(try bringIn(f, [steps], apply: false).matched.count == 1)
        #expect(try f.store.book(id: first) != nil)
    }

    @Test func aBookThatFitsOnlyLooselyIsAskedAbout() throws {
        let f = try F()
        try add(f, "Walden: Or, Life in the Woods", "Henry David Thoreau")
        let report = try bringIn(f, [walden(finished: evening(12, 2))], apply: false)
        #expect(report.toChoose.map(\.note) == ["Close to a book you have"] && report.toChoose.first?.candidates.count == 1)
    }

    @Test func theEditionTellsTwoAlikeApart() throws {
        let f = try F()
        try add(f, "Walden", "Henry David Thoreau") { $0.asin = "B00AAAAAAA" }
        let audio = try add(f, "Walden", "Henry David Thoreau") { $0.asin = "B00BBBBBBB" }
        var book = walden(finished: evening(12, 2))
        book.asin = "B00BBBBBBB"
        try bringIn(f, [book])
        #expect(try f.store.readings(forBook: audio).count == 1)
    }

    // MARK: Found by the review

    @Test func aBookBroughtInAsBeingReadIsFinishedOnceItIsFinishedThere() throws {
        for started in [evening(12, 1), nil] {
            let f = try F()
            let id = try add(f, "Walden", "Henry David Thoreau")
            var reading = walden(shelf: "currently_reading")
            reading.started = started
            try bringIn(f, [reading])
            #expect(try f.store.book(id: id)?.readStatus == .inProgress)
            try bringIn(f, [walden(finished: evening(12, 14))])
            #expect(try f.store.book(id: id)?.readStatus == .finished && f.store.readings(forBook: id).count == 1)
            _ = try f.service.undoLast()
            #expect(try f.store.book(id: id)?.readStatus == .inProgress && f.store.readings(forBook: id).isEmpty)
        }
    }

    @Test func aBookBegunAgainHereAfterThatFinishStaysBeingRead() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau") { $0.readStatus = .inProgress; $0.dateStarted = evening(12, 10) }
        try bringIn(f, [walden(finished: evening(12, 2))])
        #expect(try f.store.book(id: id)?.readStatus == .inProgress && f.store.readings(forBook: id).count == 1)
    }

    @Test func anAnswerCanBeChangedAndItsSessionsMove() throws {
        let f = try F()
        let (first, second) = try twoSteps(f)
        // Before it is brought in, and after, the book can be chosen again.
        let picked = try bringIn(f, [steps], sessions(3, of: "6"), answers: ["6": second], apply: false)
        #expect(picked.matched.first?.sources.first?.readwiseId == "6" && picked.matched.first?.sources.first?.current == second)
        #expect(picked.matched.first?.sources.first?.candidates.count == 2)
        try bringIn(f, [steps], sessions(3, of: "6"), answers: ["6": second])
        let again = try bringIn(f, [steps], sessions(3, of: "6"))
        #expect(again.changesNothing && again.settled.map(\.readwiseId) == ["6"] && again.settled.first?.current == second)
        let moved = try bringIn(f, [steps], sessions(3, of: "6"), answers: ["6": first])
        #expect(moved.matched.first?.note.hasSuffix("; moves 3 sessions here") == true)
        #expect(try f.store.readingSessions(forBook: first).count == 3 && f.store.readingSessions(forBook: second).isEmpty)
        _ = try f.service.undoLast()
        #expect(try f.store.readingSessions(forBook: second).count == 3 && f.store.readingSessions(forBook: first).isEmpty)
    }

    @Test func leavingOutABookBroughtInTakesItsSessionsOut() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        let book = walden(shelf: "paused")
        try bringIn(f, [book], sessions(2, of: "1"))
        let out = try bringIn(f, [book], sessions(2, of: "1"), answers: ["1": nil])
        #expect(out.matched.map(\.note) == ["Takes out 2 sessions"])
        #expect(try f.store.readingSessions(forBook: id).isEmpty)
        #expect(try bringIn(f, [book], sessions(2, of: "1")).changesNothing)
    }

    @Test func aBookThatNeedsAttentionKeepsItsAnswerAndItsReading() throws {
        let f = try F()
        let (first, second) = try twoSteps(f)
        try bringIn(f, [steps], sessions(1, of: "6"), answers: ["6": second])
        try f.store.setNeedsAttention(flagging: [second], clearing: [])
        try bringIn(f, [steps], sessions(2, of: "6"))
        #expect(try f.store.readings(forBook: first).isEmpty && f.store.readingSessions(forBook: first).isEmpty)
        #expect(try f.store.readingSessions(forBook: second).count == 2)
        #expect(try f.store.book(id: second)?.needsAttention == true)
        // Alone, it is still a book the library has.
        let g = try F()
        let only = try add(g, "Walden", "Henry David Thoreau")
        try g.store.setNeedsAttention(flagging: [only], clearing: [])
        #expect(try bringIn(g, [walden(finished: evening(12, 2))], apply: false).notInLibrary.isEmpty)
    }

    @Test func sessionsDeletedWithTheirBookThereAreRemovedHere() throws {
        for books in [[walden(shelf: "deleted")], [walden(shelf: "interested")], []] {
            let f = try F()
            let id = try add(f, "Walden", "Henry David Thoreau")
            try bringIn(f, [walden(shelf: "paused")], sessions(2, of: "1"))
            let gone = sessions(2, of: "1").map { one in
                var one = one
                one.isDeleted = true
                return one
            }
            let report = try bringIn(f, books, gone)
            #expect(report.matched.map(\.note) == ["Removes 2 sessions deleted in Readwise"])
            #expect(try f.store.readingSessions(forBook: id).isEmpty)
            _ = try f.service.undoLast()
            #expect(try f.store.readingSessions(forBook: id).count == 2)
        }
    }

    @Test func anUndatedFinishAndADatedOneOfOneBookAreOneReading() throws {
        for finishes in [[nil, evening(12, 3)], [evening(12, 3), nil]] {
            let f = try F()
            let id = try add(f, "Walden", "Henry David Thoreau")
            try bringIn(f, [walden("1", finished: finishes[0]), walden("2", finished: finishes[1])])
            #expect(try f.store.readings(forBook: id).map { $0.finished != nil } == [true])
        }
    }

    @Test func daysAreCountedRightWhereTheClocksChangeAtMidnight() throws {
        var santiago = Calendar(identifier: .gregorian)
        santiago.timeZone = try #require(TimeZone(identifier: "America/Santiago"))
        let eve = try #require(santiago.date(from: DateComponents(year: 2026, month: 9, day: 5, hour: 12)))
        for (day, apart) in [(5, 0), (6, 1), (7, 2), (9, 4)] {
            let other = try #require(santiago.date(from: DateComponents(year: 2026, month: 9, day: day, hour: 12)))
            #expect(HistoryPlan.daysApart(eve, other, in: santiago) == apart && HistoryPlan.daysApart(other, eve, in: santiago) == apart)
        }
    }

    @Test func aStartGivenToABookBeingReadIsSaid() throws {
        let f = try F()
        try add(f, "Walden", "Henry David Thoreau") { $0.readStatus = .inProgress }
        var reading = walden(shelf: "currently_reading")
        reading.started = evening(12, 1)
        #expect(try bringIn(f, [reading]).matched.map(\.note) == ["Adds the day it was started"])
    }

    // MARK: What the owner put right here stays

    @Test func aReadingTakenAwayHereIsNotBroughtInAgain() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        let books = [walden(finished: evening(12, 2), rating: 4)]
        try bringIn(f, books, sessions(2, of: "1"))
        let line = try #require(try f.store.readings(forBook: id).first?.id)
        try f.store.removeReading(id: line)
        #expect(try bringIn(f, books, sessions(2, of: "1")).changesNothing)
        #expect(try f.store.readings(forBook: id).isEmpty)
        // A session more is still brought in, and alone.
        #expect(try bringIn(f, books, sessions(3, of: "1")).matched.map(\.note) == ["Adds 1 session"])
        #expect(try f.store.readings(forBook: id).isEmpty)
    }

    @Test func aReadingHadAlreadyAndTakenAwayLaterIsNotBroughtInAgain() throws {
        let f = try F()
        // Brought in from a reading history first: Readwise Books says the same.
        let id = try add(f, "Walden", "Henry David Thoreau") { $0.setReadStatus(.finished, on: self.evening(12, 2)); $0.rating = 4 }
        let books = [walden(finished: evening(12, 2), rating: 4)]
        #expect(try bringIn(f, books).changesNothing)
        let line = try #require(try f.store.readings(forBook: id).first?.id)
        try f.store.removeReading(id: line)
        #expect(try bringIn(f, books).changesNothing)
        #expect(try f.store.readings(forBook: id).isEmpty)
    }

    @Test func aDayPutRightHereIsNotASecondReading() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        let books = [walden(finished: evening(12, 12))]
        try bringIn(f, books)
        let line = try #require(try f.store.readings(forBook: id).first?.id)
        try f.store.changeReading(id: line, to: evening(12, 1))
        #expect(try bringIn(f, books).changesNothing)
        #expect(try f.store.readings(forBook: id).map(\.finished) == [evening(12, 1)])
    }

    @Test func aBookTakenOutOfUpNextOrTakenUpAgainStaysSo() throws {
        let f = try F()
        let kim = try add(f, "Kim", "Rudyard Kipling"), walden = try add(f, "Walden", "Henry David Thoreau")
        let books = [
            ReadwiseBook(id: "5", title: "Kim", authors: ["Rudyard Kipling"], shelf: "want_to_read"),
            self.walden(shelf: "did_not_finish"),
        ]
        try bringIn(f, books)
        #expect(try f.store.upNextIds() == [kim])
        try f.service.removeFromUpNext([kim])
        try f.service.setReadStatus(.inProgress, for: [walden])
        #expect(try bringIn(f, books).changesNothing)
        #expect(try f.store.upNextIds().isEmpty && f.store.book(id: walden)?.readStatus == .inProgress)
    }

    @Test func aRatingGivenThereLaterIsBroughtInWithoutTheReading() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        try bringIn(f, [walden(finished: evening(12, 2))])
        try f.store.removeReading(id: try #require(try f.store.readings(forBook: id).first?.id))
        #expect(try bringIn(f, [walden(finished: evening(12, 2), rating: 4)]).matched.map(\.note) == ["Adds a rating"])
        #expect(try f.store.readings(forBook: id).isEmpty && f.store.book(id: id)?.rating == 4)
        // Read again there: that is new.
        #expect(try bringIn(f, [walden(finished: evening(12, 20), rating: 4)]).matched.count == 1)
        #expect(try f.store.readings(forBook: id).count == 1)
    }

    @Test func afterUndoItCanAllBeBroughtInAgain() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        try bringIn(f, [walden(finished: evening(12, 2))])
        try f.service.undoLast()
        try bringIn(f, [walden(finished: evening(12, 2))])
        #expect(try f.store.readings(forBook: id).count == 1)
        // And saying it is another book brings it in there.
        let other = try add(f, "Walden Two", "Henry David Thoreau")
        try bringIn(f, [walden(finished: evening(12, 2))], answers: ["1": other])
        #expect(try f.store.readings(forBook: other).count == 1)
    }

    /// What was here already is remembered too, once something is brought in.
    @Test func aReadingThatWasHereBeforeIsNotBroughtInOnceItsDayIsPutRight() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau") { $0.setReadStatus(.finished, on: evening(12, 12)) }
        try add(f, "Kim", "Rudyard Kipling")
        let books = [
            walden(finished: evening(12, 12)), ReadwiseBook(id: "5", title: "Kim", authors: ["Rudyard Kipling"], shelf: "finished", finished: evening(12, 1)),
        ]
        #expect(try bringIn(f, books).matched.map(\.title) == ["Kim"])
        try f.store.changeReading(id: try #require(try f.store.readings(forBook: id).first?.id), to: evening(12, 1))
        #expect(try bringIn(f, books).changesNothing)
    }

    /// A day that many books were marked finished on is no finish to rely on, and gives way
    /// to one Readwise knows; but not the reading its other entry was brought in as.
    @Test func theReadingOfOneEntryIsNotGivenTheDayOfTheOther() throws {
        let f = try F()
        for index in 0..<8 { try add(f, "Book \(index)", "An Author") { $0.setReadStatus(.finished, on: self.evening(11, 2)) } }
        let id = try add(f, "Walden", "Henry David Thoreau") { $0.setReadStatus(.finished, on: evening(11, 2)) }
        try add(f, "Kim", "Rudyard Kipling")
        let kim = ReadwiseBook(id: "5", title: "Kim", authors: ["Rudyard Kipling"], shelf: "finished", finished: evening(12, 1))
        try bringIn(f, [walden("1", finished: evening(11, 2)), kim])
        try bringIn(f, [walden("1", finished: evening(11, 2)), kim, walden("2", finished: evening(12, 14))])
        let days = try f.store.readings(forBook: id).compactMap(\.finished).map { Calendar.current.startOfDay(for: $0) }
        #expect(Set(days) == Set([evening(11, 2), evening(12, 14)].map { Calendar.current.startOfDay(for: $0) }))
    }

    @Test func aRatingBeyondReasonDoesNotStopTheApp() throws {
        let f = try F()
        let id = try add(f, "Walden", "Henry David Thoreau")
        try bringIn(f, [walden(finished: evening(12, 2), rating: 1e30)])
        #expect(try f.store.book(id: id)?.rating == 5)
    }

    @Test func whatCouldNotBeReadIsCounted() throws {
        let f = try F()
        let read = ReadwiseBooksRead(books: [], sessions: [], unread: 3)
        #expect(try f.service.bringInReadwiseBooks(read, apply: false).unread == 3)
    }

    // MARK: At the size of a library

    @Test func aLargeLibraryIsReadNoMoreOftenThanASmallOne() throws {
        func reads(_ count: Int) throws -> (Int, TimeInterval) {
            let f = try F()
            for index in 0..<count { try add(f, "Book \(index)", "Author \(index % 50)") }
            let books = (0..<count).map {
                ReadwiseBook(id: "\($0)", title: "Book \($0)", authors: ["Author \($0 % 50)"], shelf: "finished", finished: evening(1 + $0 % 12, 3))
            }
            let all = books.flatMap { sessions(5, of: $0.id) }
            let began = Date()
            let made = try WholeLibraryReads.counted { try bringIn(f, books, all) }
            #expect(try f.store.readingSessions().count == count * 5)
            return (made, Date().timeIntervalSince(began))
        }
        let small = try reads(10), large = try reads(1000)
        #expect(large.0 == small.0)
        #expect(large.1 < 10)
    }
}

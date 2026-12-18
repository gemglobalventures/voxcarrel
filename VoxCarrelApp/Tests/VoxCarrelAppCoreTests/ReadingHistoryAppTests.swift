import Foundation
import Testing
@testable import VoxCarrelCore

@testable import VoxCarrelAppCore

/// The Goodreads and StoryGraph import in the app: a sheet that says what would change,
/// then brings it in as one undoable operation.
@MainActor
@Suite struct ReadingHistoryAppTests {
    static let goodreads = #"""
        Book Id,Title,Author,Author l-f,Additional Authors,ISBN,ISBN13,My Rating,Average Rating,Publisher,Binding,Number of Pages,Year Published,Date Read,Date Added,Bookshelves,Exclusive Shelf,Read Count
        1,"Kim (India, #1)",Rudyard Kipling,"Kipling, Rudyard",,"=""0141326417""","=""9780441013593""",4,3.9,Penguin,Kindle Edition,336,1901,2026/01/12,2026/01/02,,read,1
        2,Dracula,Bram Stoker,"Stoker, Bram",,"=""""","=""""",0,4.0,Penguin,Paperback,418,1897,,2025/11/03,,read,1
        4,Emma,Jane Austen,"Austen, Jane",,"=""""","=""""",0,4.0,Penguin,Hardcover,474,1815,,2026/02/14,to-read,to-read,0

        """#

    private func file(_ text: String, in h: Harness) throws -> URL {
        let url = h.root.appendingPathComponent("export-\(UUID().uuidString).csv")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// Two of the export's books, held on Kindle: Emma is not in the library.
    @discardableResult
    private func kimAndDracula(_ h: Harness) async throws -> [Int64] {
        let store = try h.store()
        var ids: [Int64] = []
        for (title, author) in [("Kim", "Rudyard Kipling"), ("Dracula", "Bram Stoker")] {
            var book = Book(metadata: BookMetadata(title: title, authors: [author]), folderPath: nil, needsAttention: false)
            book.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
            ids.append(try #require(try store.insert(book, files: []).id))
        }
        await h.model.reloadAll()
        return ids
    }

    private func readingCount(_ h: Harness) throws -> Int {
        try h.store().allReadings().count
    }

    private func review(_ h: Harness) throws -> ReadingHistoryReport {
        let session = try #require(h.model.readingHistory)
        guard case .review(let report) = session.stage else {
            Issue.record("stage is \(session.stage)")
            return ReadingHistoryReport()
        }
        return report
    }

    @Test func aGoodreadsFileOpensTheSheetInReview() async throws {
        let h = try await Harness.empty()
        try await kimAndDracula(h)
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        #expect(h.model.readingHistory?.source == .goodreads)
        let report = try review(h)
        #expect(report.matched.map(\.title) == ["Kim", "Dracula"])
        #expect(report.notInLibrary.map(\.title) == ["Emma"])
        #expect(try readingCount(h) == 0)
        #expect(h.model.windowSheet(progressDue: true)?.id == "readingHistory")
    }

    @Test func confirmBringsItIn() async throws {
        let h = try await Harness.empty()
        let ids = try await kimAndDracula(h)
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        let session = try #require(h.model.readingHistory)
        await session.confirm()
        guard case .done = session.stage else { Issue.record("stage is \(session.stage)"); return }
        let store = try h.store()
        #expect(try store.readings(forBook: ids[0]).count == 1)
        #expect(try store.book(id: ids[0])?.rating == 4)
        #expect(try store.books().count == 2)
        #expect(h.model.canUndo)
    }

    @Test func aWantedBookYouHaveGoesInUpNextAndUndoTakesItOut() async throws {
        let h = try await Harness.empty()
        try await kimAndDracula(h)
        var emma = Book(metadata: BookMetadata(title: "Emma", authors: ["Jane Austen"]), folderPath: nil, needsAttention: false)
        emma.externalCopies = [ExternalCopy(kind: .kindle, form: .ebook, holding: .purchased)]
        try h.store().insert(emma, files: [])
        await h.model.reloadAll()
        let before = h.model.upNextCount

        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        let report = try review(h)
        #expect(report.matched.first { $0.title == "Emma" }?.note == "Adds to Up Next")
        await try #require(h.model.readingHistory).confirm()
        #expect(h.model.upNextCount == before + 1)

        await h.model.undo()
        #expect(h.model.upNextCount == before)
    }

    @Test func cancelChangesNothing() async throws {
        let h = try await Harness.empty()
        try await kimAndDracula(h)
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        h.model.readingHistory?.cancel()
        #expect(h.model.readingHistory == nil)
        #expect(try readingCount(h) == 0)
        #expect(!h.model.canUndo)
    }

    @Test func theOldListCommandHandsItOver() async throws {
        let h = try await Harness.empty()
        h.model.askWhereListIsHeld(try file(Self.goodreads, in: h))
        #expect(h.model.heldListFile == nil)
        #expect(h.model.readingHistory != nil)
        await h.model.settle()
        #expect(try review(h).notInLibrary.count == 3)
    }

    @Test func booksNotInTheLibraryAreListedAndNothingIsMadeOfThem() async throws {
        let h = try await Harness.empty()
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        let report = try review(h)
        #expect(report.notInLibrary.map(\.title) == ["Kim", "Dracula", "Emma"])
        #expect(report.notInLibrary.first?.authors == ["Rudyard Kipling"])
        #expect(report.changesNothing)
        #expect(ReadingHistoryText.notInLibraryTitle == "Not in your library")
        #expect(ReadingHistoryText.notInLibraryNote == "VoxCarrel keeps the books you have. These are left as they are.")
        #expect(ReadingHistoryText.done == "Brought in. Edit ▸ Undo takes all of it back.")
        #expect(try h.store().books().isEmpty)
    }

    @Test func aFileThatIsNoHistorySaysSo() async throws {
        let h = try await Harness.empty()
        await h.model.beginReadingHistory(fromFile: try file("Title,Author\nDracula,Bram Stoker\n", in: h))
        #expect(h.model.readingHistory?.stage == .failed("That file is not a reading history. Export one from Goodreads or StoryGraph."))
    }

    @Test func undoAfterwards() async throws {
        let h = try await Harness.empty()
        let ids = try await kimAndDracula(h)
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        await h.model.readingHistory?.confirm()
        #expect(try readingCount(h) > 0)
        await h.model.undo()
        #expect(try readingCount(h) == 0)
        #expect(try h.store().book(id: ids[0])?.rating == 0)
    }

    @Test func aRefusedImportGoesBackToReviewAndSaysSo() async throws {
        let h = try await Harness.empty()
        try await kimAndDracula(h)
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        let session = try #require(h.model.readingHistory)
        let shown = try review(h)
        h.model.busyLabel = "Something else"
        await session.confirm()
        #expect(session.stage == .review(shown))
        #expect(session.notice == "VoxCarrel is busy with something else. Try again in a moment.")
        h.model.busyLabel = nil
        #expect(try readingCount(h) == 0 && !h.model.canUndo)
        await session.confirm()
        guard case .done = session.stage else { Issue.record("stage is \(session.stage)"); return }
        #expect(session.notice == nil)
        #expect(try readingCount(h) > 0)
    }

    @Test func cancelWhileReadingLeavesAndDropsTheLateResult() async throws {
        let h = try await Harness.empty()
        h.model.askWhereListIsHeld(try file(Self.goodreads, in: h))
        let session = try #require(h.model.readingHistory)
        #expect(session.stage == .reading)
        session.cancel()
        #expect(h.model.readingHistory == nil)
        await h.model.settle()
        #expect(session.stage == .reading)
        #expect(h.model.readingHistory == nil)
    }

    @Test func aSecondConfirmWhileWorkingBringsInNothingMore() async throws {
        let h = try await Harness.empty()
        try await kimAndDracula(h)
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        let session = try #require(h.model.readingHistory)
        let other = Task { await session.confirm() }
        await session.confirm()
        await other.value
        guard case .done = session.stage else { Issue.record("stage is \(session.stage)"); return }
        // One operation: one Undo takes it all back.
        await h.model.undo()
        #expect(try readingCount(h) == 0)
        #expect(!h.model.canUndo)
    }

    @Test func aProblemIsSaidInWordsAPersonReads() async throws {
        let h = try await Harness.empty()
        try await kimAndDracula(h)
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        let session = try #require(h.model.readingHistory)
        // As if a merge of books had been cut short: every change is refused until it is put right.
        let intent = LibraryService(store: try h.store()).mergeIntentURL
        try FileManager.default.createDirectory(at: intent.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: intent)
        await session.confirm()
        guard case .failed(let text) = session.stage else { Issue.record("stage is \(session.stage)"); return }
        #expect(text == UserMessage.text(for: LibraryError.mergeInterrupted))
        #expect(!text.contains("VoxCarrelCore"))
    }

    @Test func theLineAboveTheReviewSaysWhatIsInTheFile() {
        let line = ReadingHistoryReport.Line(title: "Kim", authors: ["Rudyard Kipling"], note: "Fits more than one book")
        func report(_ change: (inout ReadingHistoryReport) -> Void) -> ReadingHistoryReport {
            var report = ReadingHistoryReport()
            change(&report)
            return report
        }
        let allLeftOut = report { $0.notMatched = [line]; $0.skipped = [line] }
        let hereAndLeftOut = report { $0.nothingNew = 3; $0.notMatched = [line] }
        let onlyMissing = report { $0.notInLibrary = [line] }
        let allHere = report { $0.nothingNew = 4 }
        let noRows = ReadingHistoryReport()
        let adds = report { $0.matched = [line] }
        #expect(ReadingHistoryText.nothingToBringIn(allLeftOut) == "Nothing in this file adds to a book you have.")
        #expect(ReadingHistoryText.nothingToBringIn(hereAndLeftOut) == "Nothing in this file adds to a book you have.")
        #expect(ReadingHistoryText.nothingToBringIn(onlyMissing) == "Nothing in this file adds to a book you have.")
        #expect(ReadingHistoryText.nothingToBringIn(allHere) == "Everything in this file is already here.")
        #expect(ReadingHistoryText.nothingToBringIn(noRows) == "This file has no rows.")
        #expect(ReadingHistoryText.nothingToBringIn(adds) == nil)
        #expect([allLeftOut, hereAndLeftOut, onlyMissing, adds].allSatisfy(ReadingHistoryText.showsGroups))
        #expect(!ReadingHistoryText.showsGroups(allHere) && !ReadingHistoryText.showsGroups(noRows))
    }

    @Test func aRowThatFitsTwoBooksIsListedAsLeftOut() async throws {
        let h = try await Harness.empty()
        let ids = try await kimAndDracula(h)
        var twin = try #require(try h.store().book(id: ids[0]))
        twin.id = nil
        _ = try h.store().insert(twin, files: [])
        await h.model.beginReadingHistory(fromFile: try file(
            "Title,Author,My Rating,Date Read,Exclusive Shelf\nKim,Rudyard Kipling,5,2026/01/05,read\n", in: h))
        let report = try review(h)
        #expect(report.notMatched.map(\.note) == ["Fits more than one book"])
        #expect(ReadingHistoryText.nothingToBringIn(report) == "Nothing in this file adds to a book you have.")
        #expect(ReadingHistoryText.showsGroups(report))
    }

    @Test func theStatisticsPageFollowsAnImportAndItsUndo() async throws {
        let h = try await Harness.empty()
        try await kimAndDracula(h)
        h.model.sidebarSelection = .statistics
        await h.model.latestReload?.value
        await h.model.statistics.reload()
        #expect(h.model.statistics.reading.books == 0)
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        await h.model.readingHistory?.confirm()
        #expect(h.model.statistics.reading.books > 0)
        await h.model.undo()
        #expect(h.model.statistics.reading.books == 0)
    }
}

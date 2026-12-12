import Foundation
import Testing
import VoxCarrelCore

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
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        #expect(h.model.readingHistory?.source == .goodreads)
        #expect(try review(h).newRead.count > 0)
        #expect(h.model.sidebar.readNotOwnedCount == 0 && h.model.sidebar.wishListCount == 0)
        #expect(h.model.windowSheet(progressDue: true)?.id == "readingHistory")
    }

    @Test func confirmBringsItIn() async throws {
        let h = try await Harness.empty()
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        let session = try #require(h.model.readingHistory)
        await session.confirm()
        guard case .done = session.stage else { Issue.record("stage is \(session.stage)"); return }
        let worker = try #require(h.model.worker)
        #expect(try await !worker.rows(for: .readNotOwned, search: "").isEmpty)
        #expect(h.model.sidebar.readNotOwnedCount > 0 && h.model.sidebar.wishListCount == 1)
        #expect(h.model.libraryEntries.contains(.readNotOwned) && h.model.libraryEntries.contains(.wishList))
    }

    @Test func cancelChangesNothing() async throws {
        let h = try await Harness.empty()
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        h.model.readingHistory?.cancel()
        #expect(h.model.readingHistory == nil)
        let worker = try #require(h.model.worker)
        #expect(try await worker.rows(for: .readNotOwned, search: "").isEmpty)
        #expect(try await worker.rows(for: .wishList, search: "").isEmpty)
        #expect(!h.model.canUndo)
    }

    @Test func theOldListCommandHandsItOver() async throws {
        let h = try await Harness.empty()
        h.model.askWhereListIsHeld(try file(Self.goodreads, in: h))
        #expect(h.model.heldListFile == nil)
        #expect(h.model.readingHistory != nil)
        await h.model.settle()
        #expect(try review(h).newRead.count > 0)
    }

    @Test func aFileThatIsNoHistorySaysSo() async throws {
        let h = try await Harness.empty()
        await h.model.beginReadingHistory(fromFile: try file("Title,Author\nDracula,Bram Stoker\n", in: h))
        #expect(h.model.readingHistory?.stage == .failed("That file is not a reading history. Export one from Goodreads or StoryGraph."))
    }

    @Test func undoAfterwards() async throws {
        let h = try await Harness.empty()
        await h.model.beginReadingHistory(fromFile: try file(Self.goodreads, in: h))
        await h.model.readingHistory?.confirm()
        let worker = try #require(h.model.worker)
        #expect(try await !worker.rows(for: .readNotOwned, search: "").isEmpty)
        await h.model.undo()
        #expect(try await worker.rows(for: .readNotOwned, search: "").isEmpty)
        #expect(try await worker.rows(for: .wishList, search: "").isEmpty)
    }
}

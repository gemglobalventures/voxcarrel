// Columns from the design, not yet checked against a real export.
import Foundation
import Testing

@testable import VoxCarrelCore

@Suite struct ReadingHistoryFileTests {
    private func file(_ name: String) -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: "csv", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url)
        else { fatalError("missing fixture \(name).csv") }
        return data
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func goodreads(_ title: String) throws -> ReadingHistoryItem {
        let found = try ReadingHistoryFile.items(in: file("goodreads-export")).items.first { $0.title == title }
        return try #require(found)
    }

    private func storyGraph(_ title: String) throws -> ReadingHistoryItem {
        let found = try ReadingHistoryFile.items(in: file("storygraph-export")).items.first { $0.title == title }
        return try #require(found)
    }

    @Test func goodreadsIsKnownByItsShelfColumn() {
        #expect(ReadingHistoryFile.source(of: file("goodreads-export")) == .goodreads)
        #expect(ReadingHistoryFile.source(of: file("storygraph-export")) == .storyGraph)
        let libro = "Title,Type,Author(s),Narrator(s),ISBN,Publication Date,Date Purchased,URL\nKim,Audiobook,Rudyard Kipling,,,,\"August 12, 2025\",\n"
        #expect(ReadingHistoryFile.source(of: Data(libro.utf8)) == nil)
    }

    @Test func aReadRowHasItsDate() throws {
        let kim = try goodreads("Kim")
        #expect(kim.readOn == [day(2026, 1, 12)] && kim.shelf == .read)
    }

    @Test func aReadRowWithNoDate() throws {
        let dracula = try goodreads("Dracula")
        #expect(dracula.readOn == [] && dracula.timesRead == 1 && dracula.shelf == .read)
    }

    @Test func readTwiceWithOneDate() throws {
        let book = try goodreads("Middlemarch")
        #expect(book.readOn.count == 1 && book.timesRead == 2)
    }

    @Test func storyGraphGivesEveryDate() throws {
        let book = try storyGraph("Frankenstein")
        #expect(book.readOn == [day(2024, 2, 10), day(2026, 3, 4)] && book.timesRead == 2)
    }

    @Test func shelves() throws {
        #expect(try goodreads("Emma").shelf == .wanted)
        #expect(try goodreads("Ulysses").shelf == .reading)
        #expect(try storyGraph("The Odyssey").shelf == .wanted)
        #expect(try storyGraph("Moby-Dick").shelf == .reading)
        #expect(try storyGraph("Candide").shelf == .didNotFinish)
    }

    @Test func ratings() throws {
        #expect(try goodreads("Kim").rating == 4)
        #expect(try goodreads("Dracula").rating == 0)
        #expect(try storyGraph("Frankenstein").rating == 4)
        #expect(try storyGraph("The Time Machine").rating == 3)
        #expect(try storyGraph("Walden").rating == 5)
    }

    @Test func isbnInGoodreadsWrapping() throws {
        #expect(try goodreads("Kim").isbn == "9780441013593")
        #expect(try goodreads("Dracula").isbn == nil)
        #expect(try storyGraph("Walden").isbn == "9780143039822")
    }

    @Test func seriesWrittenInTheTitle() throws {
        let kim = try goodreads("Kim")
        #expect(kim.series == "India" && kim.seriesNumber == "1")
        #expect(try goodreads("Dracula").series == nil)
    }

    @Test func bindingGivesTheForm() throws {
        #expect(try goodreads("Middlemarch").form == .audio)
        #expect(try goodreads("Kim").form == .ebook)
        #expect(try goodreads("Dracula").form == nil)
        #expect(try storyGraph("Frankenstein").form == .audio)
    }

    @Test func pagesAuthorsAndExtraAuthors() throws {
        #expect(try goodreads("Kim").pageCount == 336)
        #expect(try goodreads("Persuasion").authors == ["Jane Austen", "Anonymous Helper"])
        #expect(try storyGraph("The Time Machine").authors == ["H. G. Wells"])
    }

    @Test func aRowWithNoTitleIsUnreadable() throws {
        let goodreads = try ReadingHistoryFile.items(in: file("goodreads-export"))
        #expect(goodreads.unreadable == [6] && goodreads.items.count == 6 && goodreads.source == .goodreads)
        let story = try ReadingHistoryFile.items(in: file("storygraph-export"))
        #expect(story.unreadable == [7] && story.items.count == 6 && story.source == .storyGraph)
    }

    @Test func aFileThatIsNotAHistory() {
        let plain = Data("Title\nKim\nDracula\n".utf8)
        #expect(throws: ReadingHistoryFile.Problem.notAReadingHistory) { try ReadingHistoryFile.items(in: plain) }
        #expect(throws: ReadingHistoryFile.Problem.notAList) { try ReadingHistoryFile.items(in: Data()) }
    }

    @Test func datesInBothWritings() throws {
        let text = "Title,Authors,Read Status,Dates Read\nA,X,read,2026-01-12\nB,X,read,2026/01/12\n"
        let items = try ReadingHistoryFile.items(in: Data(text.utf8)).items
        #expect(items.map(\.readOn) == [[day(2026, 1, 12)], [day(2026, 1, 12)]])
    }
}

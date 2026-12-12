import Foundation
import Testing
import VoxCarrelCore

@testable import VoxCarrelAppCore

/// What a library card says: its words and numbers, from the figures alone.
@Suite struct LibraryCardTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func book(
        _ id: Int64, _ title: String = "Book", author: String = "Ann Author", rating: Int = 0,
        hours: Double? = nil, pages: Int? = nil, notOwned: Holding? = nil, status: ReadStatus = .finished
    ) -> Book {
        var book = Book(metadata: BookMetadata(title: title, authors: [author]), folderPath: nil, needsAttention: false)
        book.id = id
        // A book that has readings is finished: the readings of an unread one do not count.
        book.readStatus = status
        book.rating = rating
        book.durationSeconds = hours.map { $0 * 3600 }
        book.pageCount = pages
        if let notOwned {
            book.externalCopies = [ExternalCopy(kind: .other, form: .ebook, placeName: "Goodreads", holding: notOwned)]
        }
        return book
    }

    private func reading(_ id: Int64, _ bookId: Int64, _ date: Date?) -> Reading {
        Reading(id: id, bookId: bookId, finished: date, basis: .source)
    }

    /// `count` books read in 2026, one a day from 1 January, with the ids 1...count.
    private func year(
        count: Int, rated: (Int64) -> Int = { _ in 0 }, hours: Double? = nil, pages: Int? = nil,
        choices: LibraryCardContent.Choices = .init(), audio: Bool = true
    ) -> (LibraryCardContent, ReadingFigures) {
        var books: [Int64: Book] = [:]
        var readings: [Reading] = []
        for n in 1...Int64(count) {
            books[n] = book(n, "Title \(n)", rating: rated(n), hours: hours, pages: pages)
            readings.append(reading(n, n, day(2026, 1, Int(n))))
        }
        let figures = ReadingFigures.make(
            year: 2026, readings: readings, books: books, audioBookIds: audio ? Set(books.keys) : [],
            comicBookIds: [], calendar: calendar)
        return (
            .year(2026, figures: figures, readings: readings, books: books, choices: choices, calendar: calendar),
            figures
        )
    }

    @Test func theYearCardsTitleAndStamp() {
        let (card, _) = year(count: 42)
        #expect(card.title == "LIBRARY CARD · 2026")
        #expect(card.stamp == "42 READ")
        #expect(card.kind == .year(2026))
    }

    @Test func coversAreTheHighestRated() {
        let (card, figures) = year(count: 8, rated: { [5, 3, 5, 4, 1, 2, 4, 3][Int($0) - 1] })
        #expect(card.coverBookIds.count == 5)
        #expect(card.coverBookIds == Array(figures.highestRated.prefix(5)))
        #expect(card.coverBookIds == [3, 1, 7, 4, 8])
    }

    @Test func withNoRatingsCoversAreTheMostRecent() {
        let (card, _) = year(count: 8)
        #expect(card.coverBookIds == [8, 7, 6, 5, 4])
    }

    @Test func nineRowsThenTheRest() {
        let (many, _) = year(count: 42)
        #expect(many.rows.count == 9)
        #expect(many.more == "and 33 more")
        let (nine, _) = year(count: 9)
        #expect(nine.rows.count == 9)
        #expect(nine.more == nil)
    }

    @Test func aRowReads() {
        var steps = book(1, "The Thirty-Nine Steps", author: "John Buchan", rating: 5)
        steps.pageCount = 200
        let books: [Int64: Book] = [1: steps]
        let readings = [reading(1, 1, day(2026, 1, 12))]
        let figures = ReadingFigures.make(
            year: 2026, readings: readings, books: books, audioBookIds: [], comicBookIds: [], calendar: calendar)
        let card = LibraryCardContent.year(2026, figures: figures, readings: readings, books: books, calendar: calendar)
        #expect(card.rows == [.init(left: "12 JAN", middle: "The Thirty-Nine Steps", right: "Buchan", stars: 5)])
    }

    @Test func theRowsAreOldestFirstAndLeaveOutWhatBelongsToNoYear() {
        let books: [Int64: Book] = [
            1: book(1, "Later"), 2: book(2, "Earlier"), 3: book(3, "Undated"),
            4: book(4, "Other year"), 5: book(5, "Wished", notOwned: .wished),
            6: book(6, "Borrowed", notOwned: .readNotOwned),
        ]
        let readings = [
            reading(1, 1, day(2026, 9, 3)), reading(2, 2, day(2026, 2, 1)), reading(3, 3, nil),
            reading(4, 4, day(2025, 12, 31)), reading(5, 5, day(2026, 4, 4)), reading(6, 6, day(2026, 5, 5)),
        ]
        let figures = ReadingFigures.make(
            year: 2026, readings: readings, books: books, audioBookIds: [], comicBookIds: [], calendar: calendar)
        let card = LibraryCardContent.year(2026, figures: figures, readings: readings, books: books, calendar: calendar)
        #expect(card.rows.map(\.middle) == ["Earlier", "Borrowed", "Later"])
        #expect(card.rows.map(\.left) == ["01 FEB", "05 MAY", "03 SEP"])
        #expect(card.stamp == "3 READ")
        #expect(card.coverBookIds == [1, 6, 2])
    }

    @Test func zeroFiguresAreLeftOut() {
        let (card, _) = year(count: 6, rated: { $0 == 1 ? 5 : 0 }, hours: 10)
        #expect(card.box.map(\.label) == ["BOOKS", "HOURS", "FIVE STARS"])
        #expect(card.box.map(\.value) == ["6", "60", "1"])
    }

    @Test func aYearWithNothingToMeasureHasBooksOnly() {
        let (card, _) = year(count: 3)
        #expect(card.box.map(\.label) == ["BOOKS"])
        #expect(card.coverBookIds == [3, 2, 1])
        #expect(card.rows.map(\.stars) == [0, 0, 0])
        #expect(card.bars.map(\.label) == ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"])
        #expect(card.bars.map(\.value) == [3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test func numbersAreGroupedAndHoursAreWhole() {
        let (card, _) = year(count: 4, hours: 2.5, pages: nil)
        #expect(card.box.first { $0.label == "HOURS" }?.value == "10")
        let (paged, _) = year(count: 4, pages: 1525, audio: false)
        #expect(paged.box.first { $0.label == "PAGES" }?.value == "6,100")
    }

    @Test func hidingALine() {
        let (card, _) = year(count: 12, hours: 3, choices: .init(hidden: ["HOURS", "titles"]))
        #expect(!card.box.contains { $0.label == "HOURS" })
        #expect(card.box.contains { $0.label == "BOOKS" })
        #expect(card.rows.isEmpty)
        #expect(card.more == nil)
    }

    @Test func chosenCoversWin() {
        let (card, _) = year(count: 8, choices: .init(covers: [8, 1, 2, 3, 4]))
        #expect(card.coverBookIds == [8, 1, 2, 3, 4])
    }

    private func libraryFixture() -> (LibraryFigures, [Int64: Book]) {
        var books: [Int64: Book] = [:]
        for n in 1...8 as ClosedRange<Int64> {
            var b = book(n, "Book \(n)", author: "John Buchan", hours: Double(n), status: .unread)
            b.genres = [n % 2 == 0 ? "Mystery" : "Historical"]
            b.series = n <= 2 ? "Hannay" : nil
            books[n] = b
        }
        books[8]!.durationSeconds = 25 * 3600
        let figures = LibraryFigures.make(
            books: Array(books.values), formats: books.keys.reduce(into: [:]) { $0[$1] = ["m4b"] },
            audioBookIds: Set(books.keys), ebookBookIds: [], comicBookIds: [], calendar: calendar)
        return (figures, books)
    }

    @Test func theLibraryCard() {
        var (figures, books) = libraryFixture()
        figures.since = 2024
        let card = LibraryCardContent.library(figures: figures, books: books)
        #expect(card.title == "LIBRARY CARD · MY LIBRARY")
        #expect(card.kind == .library)
        #expect(card.stamp == "EST. 2024")
        #expect(card.rows.map(\.left) == ["AUDIOBOOKS", "MOST HELD", "LONGEST"])
        #expect(card.rows.map(\.middle) == ["8", "John Buchan, 8 books", "Book 8, 25 h"])
        #expect(card.box.map(\.label) == ["BOOKS", "SERIES", "AUTHORS", "HOURS", "UNREAD"])
        #expect(card.box.map(\.value) == ["8", "1", "1", "53", "8"])
        #expect(card.bars.map(\.label) == ["HIS", "MYS"])
        #expect(card.bars.map(\.value) == [4, 4])
    }

    @Test func theLibraryCardLeavesOutBooksNotOwned() {
        let (figures, books) = libraryFixture()
        var more = books
        more[20] = book(20, "Borrowed", hours: 90, notOwned: .readNotOwned)
        more[21] = book(21, "Wished", hours: 99, notOwned: .wished)
        let figuresWith = LibraryFigures.make(
            books: Array(more.values), formats: more.keys.reduce(into: [:]) { $0[$1] = ["m4b"] },
            audioBookIds: Set(more.keys), ebookBookIds: [], comicBookIds: [], calendar: calendar)
        let plain = LibraryCardContent.library(figures: figures, books: books, shuffle: 3)
        let with = LibraryCardContent.library(figures: figuresWith, books: more, shuffle: 3)
        #expect(plain.rows == with.rows)
        #expect(plain.box == with.box)
        for seed in 0..<20 as Range<UInt64> {
            let covers = LibraryCardContent.library(figures: figuresWith, books: more, shuffle: seed).coverBookIds
            #expect(!covers.contains(20) && !covers.contains(21))
        }
    }

    @Test func theLongestBookByPagesAndWhenThereIsNone() {
        var (figures, books) = libraryFixture()
        books[8]!.durationSeconds = nil
        books[8]!.pageCount = 1024
        let paged = LibraryCardContent.library(figures: figures, books: books)
        #expect(paged.rows.last == .init(left: "LONGEST", middle: "Book 8, 1,024 pages", right: "", stars: 0))
        figures.longest = nil
        figures.mostHeldAuthor = nil
        let none = LibraryCardContent.library(figures: figures, books: books)
        #expect(none.rows.map(\.left) == ["AUDIOBOOKS"])
    }

    @Test func shufflePicksFiveBooksThatHaveCovers() {
        let (figures, books) = libraryFixture()
        let a = LibraryCardContent.library(figures: figures, books: books, shuffle: 7)
        let b = LibraryCardContent.library(figures: figures, books: books, shuffle: 7)
        #expect(a.coverBookIds == b.coverBookIds)
        #expect(a.coverBookIds.count == 5)
        #expect(Set(a.coverBookIds).count == 5)
        #expect(Set(a.coverBookIds).isSubset(of: Set(books.keys)))
        let others = (0..<10 as Range<UInt64>).map {
            LibraryCardContent.library(figures: figures, books: books, shuffle: $0).coverBookIds
        }
        #expect(Set(others).count > 1)
        let few = LibraryCardContent.library(figures: figures, books: [1: books[1]!, 2: books[2]!], shuffle: 1)
        #expect(Set(few.coverBookIds) == [1, 2])
    }

    @Test func aLibraryWithNoYearToStateHasNoStamp() {
        var (figures, books) = libraryFixture()
        figures.since = nil
        #expect(LibraryCardContent.library(figures: figures, books: books).stamp == nil)
        figures.since = 2019
        #expect(LibraryCardContent.library(figures: figures, books: books).stamp == "EST. 2019")
    }

    @Test func aGenresLettersComeFromItsTrimmedName() {
        var (_, books) = libraryFixture()
        for id in books.keys where id % 2 == 0 { books[id]!.genres = ["  Mystery \n"] }
        let figures = LibraryFigures.make(
            books: Array(books.values), formats: books.keys.reduce(into: [:]) { $0[$1] = ["m4b"] },
            audioBookIds: Set(books.keys), ebookBookIds: [], comicBookIds: [], calendar: calendar)
        let card = LibraryCardContent.library(figures: figures, books: books)
        #expect(card.bars.map(\.label).contains("MYS"))
        #expect(!card.bars.contains { $0.label.contains(" ") })
    }

    @Test func aThinYear() {
        #expect(LibraryCardContent.yearIsThin(year(count: 4).1))
        #expect(!LibraryCardContent.yearIsThin(year(count: 5).1))
    }

    @Test func withFewRatedTheRestOfTheCoversAreTheMostRecent() {
        let (card, _) = year(count: 40, rated: { $0 == 3 ? 5 : $0 == 10 ? 4 : 0 })
        #expect(card.coverBookIds == [3, 10, 40, 39, 38])
    }

    @Test func aBookMarkedUnreadOrReadTwiceInADayIsOnTheCardOnce() {
        var books: [Int64: Book] = [1: book(1, "Once"), 2: book(2, "Unread", status: .unread)]
        books[3] = book(3, "Twice")
        let readings = [
            reading(1, 1, day(2026, 3, 1)), reading(2, 2, day(2026, 3, 2)),
            reading(3, 3, day(2026, 3, 3)), reading(4, 3, day(2026, 3, 3).addingTimeInterval(60)),
        ]
        let figures = ReadingFigures.make(
            year: 2026, readings: readings, books: books, audioBookIds: [], comicBookIds: [], calendar: calendar)
        let card = LibraryCardContent.year(2026, figures: figures, readings: readings, books: books, calendar: calendar)
        #expect(card.rows.map(\.middle) == ["Once", "Twice"])
        #expect(card.stamp == "2 READ")
    }

    @Test func whatTheCardSaysIsReadOut() {
        let (card, _) = year(count: 6, rated: { $0 == 1 ? 5 : 0 }, hours: 10)
        #expect(card.spoken == "LIBRARY CARD · 2026. 6 READ. BOOKS 6. HOURS 60. FIVE STARS 1")
    }

    @Test func theLibraryCardCountsFormsAsTheSidebarDoes() {
        let books: [Int64: Book] = [1: book(1, "Both"), 2: book(2, "Ebook"), 3: book(3, "Comic")]
        let figures = LibraryFigures.make(
            books: Array(books.values), formats: [1: ["m4b", "epub"], 2: ["epub"], 3: ["cbz"]],
            audioBookIds: [1], ebookBookIds: [1, 2, 3], comicBookIds: [3], calendar: calendar)
        let card = LibraryCardContent.library(figures: figures, books: books)
        #expect(card.rows.prefix(3).map(\.left) == ["AUDIOBOOKS", "EBOOKS", "COMICS"])
        #expect(card.rows.prefix(3).map(\.middle) == ["1", "2", "1"])
    }
}

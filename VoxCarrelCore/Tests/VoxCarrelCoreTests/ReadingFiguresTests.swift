import Foundation
import Testing
@testable import VoxCarrelCore

/// The reading and library figures are plain sums over readings and books.
@Suite struct ReadingFiguresTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    private func book(
        _ id: Int64, title: String = "Book", authors: [String] = ["Ann Author"], rating: Int = 0,
        hours: Double? = nil, pages: Int? = nil, genres: [String] = [], status: ReadStatus = .finished
    ) -> Book {
        var book = Book(metadata: BookMetadata(title: title, authors: authors))
        book.id = id
        // A book that has readings is finished: the readings of an unread one do not count.
        book.readStatus = status
        book.rating = rating
        book.durationSeconds = hours.map { $0 * 3600 }
        book.pageCount = pages
        book.genres = genres
        return book
    }

    private func reading(
        _ id: Int64, book: Int64, _ date: Date?, basis: BookEvent.Basis = .byHand
    ) -> Reading {
        Reading(id: id, bookId: book, finished: date, basis: basis)
    }

    private func make(
        year: Int?, _ readings: [Reading], _ books: [Book], audio: Set<Int64> = [], comics: Set<Int64> = [], calendar: Calendar? = nil
    ) -> ReadingFigures {
        ReadingFigures.make(
            year: year, readings: readings, books: Dictionary(uniqueKeysWithValues: books.map { ($0.id!, $0) }),
            audioBookIds: audio, comicBookIds: comics, calendar: calendar ?? self.calendar)
    }

    @Test func aYearCountsItsOwnReadings() {
        let books = [book(1), book(2), book(3), book(4)]
        let readings = [
            reading(1, book: 1, day(2026, 1, 5)), reading(2, book: 2, day(2026, 2, 5)),
            reading(3, book: 3, day(2026, 3, 5)), reading(4, book: 4, day(2025, 3, 5)),
        ]
        let figures = make(year: 2026, readings, books)
        #expect(figures.books == 3)
        #expect(figures.readingIds == [1, 2, 3])
    }

    @Test func byMonthHasTwelveSlots() {
        let readings = [
            reading(1, book: 1, day(2026, 1, 5)), reading(2, book: 1, day(2026, 1, 20)),
            reading(3, book: 1, day(2026, 3, 5)),
        ]
        #expect(make(year: 2026, readings, [book(1)]).byMonth == [2, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(make(year: nil, readings, [book(1)]).byMonth.isEmpty)
    }

    @Test func aReReadCountsTwice() {
        let readings = [reading(1, book: 1, day(2026, 1, 5)), reading(2, book: 1, day(2026, 8, 5))]
        #expect(make(year: 2026, readings, [book(1)]).books == 2)
    }

    @Test func hoursOrPagesNeverBoth() {
        let figures = make(
            year: 2026, [reading(1, book: 1, day(2026, 1, 5))], [book(1, hours: 10, pages: 300)], audio: [1])
        #expect(figures.hours.total == 10)
        #expect(figures.pages.total == 0)
    }

    @Test func aBookWithPagesAndNoAudioCountsPages() {
        let figures = make(year: 2026, [reading(1, book: 1, day(2026, 1, 5))], [book(1, hours: 10, pages: 300)])
        #expect(figures.hours.total == 0)
        #expect(figures.pages.total == 300)
    }

    @Test func aCopyWithAnAudioFormMakesABookAudio() {
        var held = book(1, hours: 4, pages: 100)
        held.externalCopies = [ExternalCopy(kind: .audible, form: .audio, holding: .purchased)]
        let figures = make(year: 2026, [reading(1, book: 1, day(2026, 1, 5))], [held])
        #expect(figures.hours.total == 4)
        #expect(figures.byForm.map(\.name) == ["Audiobook"])
    }

    @Test func theMeasureSaysWhatItRestsOn() {
        let books = [book(1, hours: 5), book(2, hours: 3), book(3)]
        let readings = (1...3).map { reading(Int64($0), book: Int64($0), day(2026, $0, 1)) }
        let figures = make(year: 2026, readings, books, audio: [1, 2, 3])
        #expect(figures.hours.fromBooks == 2)
        #expect(figures.hours.total == 8)
        #expect(figures.books == 3)
    }

    @Test func aBookWithNeitherIsStillABook() {
        let figures = make(year: 2026, [reading(1, book: 1, day(2026, 1, 5))], [book(1)])
        #expect(figures.books == 1)
        #expect(figures.hours.total == 0)
        #expect(figures.hours.fromBooks == 0)
        #expect(figures.pages.total == 0)
        #expect(figures.pages.fromBooks == 0)
        #expect(figures.fiveStar == 0)
        #expect(figures.longest == nil)
        #expect(figures.shortest == nil)
        #expect(figures.highestRated.isEmpty)
    }

    @Test func unknownDatesAreInAllTimeOnly() {
        let readings = [reading(1, book: 1, day(2026, 1, 5)), reading(2, book: 2, nil)]
        let books = [book(1), book(2)]
        let year = make(year: 2026, readings, books)
        #expect(year.books == 1)
        #expect(year.withNoDate == 0)
        let all = make(year: nil, readings, books)
        #expect(all.books == 2)
        #expect(all.withNoDate == 1)
        #expect(all.byYear == [YearCount(year: 2026, books: 1)])
        #expect(all.byMonth.isEmpty)
    }

    @Test func yearsListsOnlyYearsWithReadings() {
        let readings = [
            reading(1, book: 1, day(2024, 5, 1)), reading(2, book: 1, day(2026, 5, 1)),
            reading(3, book: 1, day(2026, 6, 1)), reading(4, book: 1, nil),
        ]
        #expect(ReadingFigures.years(in: readings, calendar: calendar) == [2026, 2024])
    }

    @Test func highestRatedOrder() {
        let books = [book(1, rating: 5), book(2, rating: 5), book(3, rating: 4), book(4)]
        let readings = [
            reading(1, book: 1, day(2026, 3, 1)), reading(2, book: 2, day(2026, 6, 1)),
            reading(3, book: 3, day(2026, 7, 1)), reading(4, book: 4, day(2026, 8, 1)),
        ]
        let figures = make(year: 2026, readings, books)
        #expect(figures.highestRated == [2, 1, 3])
        #expect(figures.fiveStar == 2)
    }

    @Test func longestAndShortestAreChosenAmongHourMeasuredBooksFirst() {
        let books = [book(1, hours: 10), book(2, hours: 2), book(3, pages: 400)]
        let readings = (1...3).map { reading(Int64($0), book: Int64($0), day(2026, $0, 1)) }
        let figures = make(year: 2026, readings, books, audio: [1, 2])
        #expect(figures.longest == 1)
        #expect(figures.shortest == 2)
        let pagesOnly = make(year: 2026, [readings[2], readings[0]], [books[2], book(1, pages: 90)])
        #expect(pagesOnly.longest == 3)
        #expect(pagesOnly.shortest == 1)
    }

    @Test func shortestIsNilWhenItWouldBeTheLongest() {
        let figures = make(year: 2026, [reading(1, book: 1, day(2026, 1, 5))], [book(1, pages: 90)])
        #expect(figures.longest == 1)
        #expect(figures.shortest == nil)
    }

    @Test func aComicIsItsOwnFormAndCountsPages() {
        let books = [book(1, hours: 5, pages: 32), book(2, pages: 200)]
        let readings = [reading(1, book: 1, day(2026, 1, 5)), reading(2, book: 2, day(2026, 2, 5))]
        let figures = make(year: 2026, readings, books, comics: [1])
        #expect(figures.hours.total == 0)
        #expect(figures.pages.total == 232)
        #expect(figures.byForm.map(\.name) == ["Comic", "Ebook"])
    }

    @Test func anAuthorListedTwiceCountsOncePerReading() {
        var twice = book(1, authors: ["Ann", "Ann", "Bo"])
        twice.narrators = ["Nina", "Nina"]
        let readings = [reading(1, book: 1, day(2026, 1, 5)), reading(2, book: 1, day(2026, 6, 5))]
        let figures = make(year: 2026, readings, [twice])
        #expect(figures.byAuthor.map(\.books) == [2, 2])
        #expect(figures.byAuthor.map(\.name) == ["Ann", "Bo"])
        #expect(figures.byNarrator.first?.books == 2)
    }

    @Test func aReadingNearNewYearLandsInItsOwnYearInAnyTimeZone() {
        var auckland = Calendar(identifier: .gregorian)
        auckland.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        let noon = { (y: Int, m: Int, d: Int) in
            auckland.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
        }
        let readings = [reading(1, book: 1, noon(2025, 12, 31)), reading(2, book: 1, noon(2026, 1, 1))]
        let books = [book(1)]
        let last = make(year: 2025, readings, books, calendar: auckland)
        let next = make(year: 2026, readings, books, calendar: auckland)
        #expect(last.readingIds == [1])
        #expect(last.byMonth[11] == 1)
        #expect(next.readingIds == [2])
        #expect(next.byMonth[0] == 1)
        #expect(ReadingFigures.years(in: readings, calendar: auckland) == [2026, 2025])
    }

    @Test func figuresCountByGenreAuthorNarratorAndForm() {
        var a = book(1, authors: ["Ann", "Bo"], genres: ["Mystery", "Crime"])
        a.narrators = ["Nina"]
        let b = book(2, authors: ["Ann"], genres: ["Mystery"])
        let c = book(3, authors: ["Cy"], genres: ["Fantasy"])
        let readings = (1...3).map { reading(Int64($0), book: Int64($0), day(2026, $0, 1)) }
        let figures = make(year: 2026, readings, [a, b, c], audio: [1])
        #expect(figures.byGenre.map(\.name) == ["Mystery", "Fantasy"])
        #expect(figures.byGenre.first?.bookIds == [1, 2])
        #expect(figures.byAuthor.map(\.name) == ["Ann", "Bo", "Cy"])
        #expect(figures.byAuthor.first?.books == 2)
        #expect(figures.byNarrator.map(\.name) == ["Nina"])
        #expect(figures.byForm.map(\.name) == ["Ebook", "Audiobook"])
    }

    @Test func aReadingOfAGoneBookIsLeftOut() {
        let figures = make(year: 2026, [reading(1, book: 9, day(2026, 1, 5))], [book(1)])
        #expect(figures.books == 0)
        #expect(figures.readingIds.isEmpty)
    }

    @Test func readNotOwnedCountsInReading() {
        var held = book(1, hours: 6)
        held.externalCopies = [
            ExternalCopy(kind: .other, form: .audio, placeName: "Goodreads", holding: .readNotOwned)
        ]
        let figures = make(year: 2026, [reading(1, book: 1, day(2026, 1, 5))], [held])
        #expect(figures.books == 1)
        #expect(figures.hours.total == 6)
    }

    @Test func wishedBooksCountInNothing() {
        var wished = book(2, hours: 6)
        wished.externalCopies = [ExternalCopy(kind: .other, form: .audio, placeName: "Goodreads", holding: .wished)]
        var read = book(3)
        read.externalCopies = [ExternalCopy(kind: .other, form: .ebook, placeName: "Goodreads", holding: .readNotOwned)]
        let own = book(1)
        #expect(make(year: 2026, [reading(1, book: 2, day(2026, 1, 5))], [wished]).books == 0)
        let library = LibraryFigures.make(
            books: [own, wished, read], formats: [:], audioBookIds: [2], ebookBookIds: [3], comicBookIds: [],
            calendar: calendar)
        #expect(library.books == 1)
    }

    @Test func libraryFiguresCountOwnedBooks() {
        var a = book(1, authors: ["Ann"], hours: 10, genres: ["Mystery"], status: .unread)
        a.series = "Saga"
        a.dateAdded = day(2020, 5, 1)
        var b = book(2, authors: ["Ann", "Bo"], genres: ["Mystery"])
        b.series = "Saga"
        b.readStatus = .finished
        b.dateAdded = day(2022, 5, 1)
        var c = book(3, authors: ["Cy"], hours: 2, genres: ["Fantasy"], status: .unread)
        c.dateAdded = day(2023, 5, 1)
        let figures = LibraryFigures.make(
            books: [a, b, c],
            formats: [1: ["m4b"], 2: ["epub", "pdf"], 3: ["cbz"]], audioBookIds: [1], ebookBookIds: [2, 3],
            comicBookIds: [3], calendar: calendar)
        #expect(figures.books == 3)
        #expect(figures.audiobooks == 1)
        #expect(figures.ebooks == 1)
        #expect(figures.comics == 1)
        #expect(figures.series == 1)
        #expect(figures.authors == 3)
        #expect(figures.hours == 12)
        #expect(figures.unread == 2)
        #expect(figures.byGenre.map(\.name) == ["Mystery", "Fantasy"])
        #expect(figures.byFormat.map(\.name) == ["cbz", "epub", "m4b", "pdf"])
        #expect(figures.mostHeldAuthor?.name == "Ann")
        #expect(figures.mostHeldAuthor?.books == 2)
        #expect(figures.longest == 1)
        #expect(figures.since == 2020)
    }

    @Test func theReadingsOfABookMarkedUnreadDoNotCount() {
        let books = [book(1), book(2, status: .unread), book(3, status: .inProgress)]
        let readings = (1...3).map { reading(Int64($0), book: Int64($0), day(2026, $0, 1)) }
        let figures = make(year: 2026, readings, books)
        #expect(figures.readingIds == [1, 3])
        #expect(make(year: nil, readings, books).books == 2)
        #expect(ReadingFigures.countsReadings(of: books[0]))
        #expect(!ReadingFigures.countsReadings(of: books[1]))
    }

    @Test func aBookCountsOnceOnOneDay() {
        let readings = [
            reading(1, book: 1, day(2026, 1, 5)), reading(2, book: 1, day(2026, 1, 5).addingTimeInterval(60)),
            reading(3, book: 2, day(2026, 1, 5)), reading(4, book: 1, day(2026, 1, 6)),
            reading(5, book: 1, nil), reading(6, book: 1, nil),
        ]
        let books = [book(1), book(2)]
        #expect(make(year: 2026, readings, books).readingIds == [1, 3, 4])
        let all = make(year: nil, readings, books)
        #expect(all.readingIds == [1, 3, 4, 5, 6])
        #expect(all.withNoDate == 2)
    }

    @Test func theBooksBehindHoursAndPages() {
        let books = [book(1, hours: 5), book(2, pages: 300), book(3), book(4, hours: 2, pages: 90)]
        let readings = [
            reading(1, book: 1, day(2026, 1, 1)), reading(2, book: 2, day(2026, 2, 1)),
            reading(3, book: 3, day(2026, 3, 1)), reading(4, book: 4, day(2026, 4, 1)),
            reading(5, book: 1, day(2026, 5, 1)),
        ]
        let figures = make(year: 2026, readings, books, audio: [1, 4])
        #expect(figures.hoursBookIds == [1, 4])
        #expect(figures.pagesBookIds == [2])
        #expect(figures.hours.fromBooks == 3)
    }

    @Test func anAudiobookWithNoLengthIsNotCountedInPages() {
        let figures = make(year: 2026, [reading(1, book: 1, day(2026, 1, 5))], [book(1, pages: 320)], audio: [1])
        #expect(figures.hours.total == 0)
        #expect(figures.pages.total == 0)
        #expect(figures.pagesBookIds.isEmpty)
        #expect(figures.books == 1)
    }

    @Test func aBookReadAndNotOwnedThatIsNotAudioIsPrintOrEbook() {
        var paper = book(1)
        paper.externalCopies = [ExternalCopy(kind: .other, form: .ebook, placeName: "Goodreads", holding: .readNotOwned)]
        var heard = book(2)
        heard.externalCopies = [ExternalCopy(kind: .other, form: .audio, placeName: "Goodreads", holding: .readNotOwned)]
        let readings = [reading(1, book: 1, day(2026, 1, 5)), reading(2, book: 2, day(2026, 2, 5)), reading(3, book: 3, day(2026, 3, 5))]
        let figures = make(year: 2026, readings, [paper, heard, book(3)])
        #expect(figures.byForm.map(\.name) == ["Audiobook", "Ebook", "Print or Ebook"])
    }

    @Test func aBlankSeriesIsNoSeries() {
        var a = book(1)
        a.series = "  "
        var b = book(2)
        b.series = " Saga "
        var c = book(3)
        c.series = "Saga"
        let figures = LibraryFigures.make(
            books: [a, b, c], formats: [:], audioBookIds: [], ebookBookIds: [], comicBookIds: [], calendar: calendar)
        #expect(figures.series == 1)
    }

    @Test func audiobooksEbooksAndComicsAreCountedAsTheSidebarCountsThem() {
        let both = book(1), audible = book(2), comic = book(3), ebook = book(4)
        var wished = book(5)
        wished.externalCopies = [ExternalCopy(kind: .other, form: .audio, placeName: "Goodreads", holding: .wished)]
        let figures = LibraryFigures.make(
            books: [both, audible, comic, ebook, wished], formats: [1: ["m4b", "epub"], 3: ["cbz"], 4: ["epub"]],
            audioBookIds: [1, 2, 5], ebookBookIds: [1, 3, 4], comicBookIds: [3], calendar: calendar)
        #expect(figures.books == 4)
        #expect(figures.audiobooks == 2)
        #expect(figures.ebooks == 2)
        #expect(figures.comics == 1)
    }

    @Test func crowdedDaysFindsTheBulkMarkedOnes() {
        let six = (1...6).map { reading(Int64($0), book: 1, day(2026, 1, 1), basis: .recovered) }
        let found = CrowdedDays.find(in: six, calendar: calendar)
        #expect(found.count == 1)
        #expect(found.first?.readingIds == [1, 2, 3, 4, 5, 6])
        #expect(found.first?.day == day(2026, 1, 1))
        #expect(CrowdedDays.find(in: Array(six.prefix(5)), calendar: calendar).isEmpty)
        let sourced = (1...6).map { reading(Int64($0), book: 1, day(2026, 1, 1), basis: .source) }
        #expect(CrowdedDays.find(in: sourced, calendar: calendar).isEmpty)
        let undated = (1...6).map { reading(Int64($0), book: 1, nil, basis: .recovered) }
        #expect(CrowdedDays.find(in: undated, calendar: calendar).isEmpty)
    }

    @Test func tenThousandBooksIsQuick() {
        var books: [Int64: Book] = [:]
        for i in 1...10_000 {
            let id = Int64(i)
            books[id] = book(
                id, title: "Book \(i)", authors: ["Author \(i % 700)"], rating: i % 6,
                hours: i % 3 == 0 ? Double(i % 20 + 1) : nil, pages: i % 3 == 1 ? 200 + i % 300 : nil,
                genres: ["Genre \(i % 40)"])
        }
        let readings = (1...12_000).map {
            reading(Int64($0), book: Int64($0 % 10_000 + 1), day(2000 + $0 % 27, $0 % 12 + 1, $0 % 28 + 1))
        }
        let audio = Set(books.keys.filter { $0 % 3 == 0 })
        let clock = ContinuousClock()
        let took = clock.measure {
            let figures = ReadingFigures.make(
                year: nil, readings: readings, books: books, audioBookIds: audio, comicBookIds: [], calendar: calendar)
            #expect(figures.books == 12_000)
        }
        #expect(took < .milliseconds(500))
    }
}

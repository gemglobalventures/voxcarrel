import Foundation
import Testing
@testable import VoxCarrelCore

/// Reading figures are worked out for the owner, for one person or for everyone.
@Suite struct ReadingFiguresPeopleTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func day(_ d: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 3, day: d))!
    }

    private func book(
        _ id: Int64, rating: Int = 0, hours: Double? = nil, pages: Int? = nil, status: ReadStatus = .finished
    ) -> Book {
        var book = Book(metadata: BookMetadata(title: "Book \(id)", authors: ["Ann Author"]))
        book.id = id
        book.readStatus = status
        book.rating = rating
        book.durationSeconds = hours.map { $0 * 3600 }
        book.pageCount = pages
        return book
    }

    private func reading(_ id: Int64, book: Int64, _ date: Date, by patron: Int64? = nil) -> Reading {
        Reading(id: id, bookId: book, finished: date, basis: .byHand, patronId: patron)
    }

    private func make(
        _ of: ReadingsOf, _ readings: [Reading], _ books: [Book], audio: Set<Int64> = []
    ) -> ReadingFigures {
        ReadingFigures.make(
            year: nil, readings: readings, books: Dictionary(uniqueKeysWithValues: books.map { ($0.id!, $0) }),
            audioBookIds: audio, comicBookIds: [], of: of, calendar: calendar)
    }

    @Test(arguments: [(ReadingsOf.owner, 2), (.patron(7), 1), (.everyone, 3)])
    func eachChoiceCountsItsOwnReadings(_ who: ReadingsOf, _ books: Int) {
        let readings = [
            reading(1, book: 1, day(1)), reading(2, book: 2, day(2)), reading(3, book: 3, day(3), by: 7),
        ]
        #expect(make(who, readings, [book(1), book(2), book(3)]).books == books)
    }

    @Test func someoneElsesReadingCountsThoughTheBookIsUnread() {
        let books = [book(1, status: .unread)]
        #expect(make(.patron(7), [reading(1, book: 1, day(1), by: 7)], books).books == 1)
        #expect(make(.owner, [reading(1, book: 1, day(1)), reading(2, book: 1, day(2), by: 7)], books).books == 0)
        // Under everyone, the owner's reading of a book they marked unread is still left out, and the other's counts.
        let everyone = make(.everyone, [reading(1, book: 1, day(1)), reading(2, book: 1, day(2), by: 7)], books)
        #expect(everyone.books == 1)
    }

    @Test func twoPeopleOnOneDayAreTwoReadingsUnderEveryone() {
        let books = [book(1)]
        #expect(make(.everyone, [reading(1, book: 1, day(1)), reading(2, book: 1, day(1), by: 7)], books).books == 2)
        #expect(make(.patron(7), [reading(1, book: 1, day(1), by: 7), reading(2, book: 1, day(1), by: 7)], books).books == 1)
    }

    @Test func ratingsAreTheOwners() {
        let books = [book(1, rating: 5), book(2, rating: 5)]
        let theirs = make(.patron(7), [reading(1, book: 1, day(1), by: 7)], books)
        #expect(theirs.fiveStar == 0)
        #expect(theirs.highestRated.isEmpty)
        let all = make(.everyone, [reading(1, book: 1, day(1), by: 7), reading(2, book: 2, day(2))], books)
        #expect(all.fiveStar == 1)
        #expect(all.highestRated == [2])
    }

    @Test func hoursAndPagesFollowThePerson() {
        let books = [book(1, hours: 10), book(2, pages: 300)]
        let readings = [reading(1, book: 1, day(1)), reading(2, book: 2, day(2), by: 7)]
        let figures = make(.patron(7), readings, books, audio: [1])
        #expect(figures.hours.total == 0)
        #expect(figures.pages.total == 300)
    }
}

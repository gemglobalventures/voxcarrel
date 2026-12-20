import Foundation
import Testing
@testable import VoxCarrelCore

/// Badges are worked out from the readings, books and marks alone, for one person.
@Suite struct BadgesTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    private func book(
        _ id: Int64, hours: Double? = nil, narrators: [String] = [], series: String? = nil,
        status: ReadStatus = .finished
    ) -> Book {
        var book = Book(metadata: BookMetadata(title: "Book \(id)", authors: ["Ann Author"]))
        book.id = id
        book.readStatus = status
        book.durationSeconds = hours.map { $0 * 3600 }
        book.narrators = narrators
        book.series = series
        return book
    }

    private func reading(_ id: Int64, book: Int64, _ date: Date?, by patron: Int64? = nil) -> Reading {
        Reading(id: id, bookId: book, finished: date, basis: .byHand, patronId: patron)
    }

    private func earned(
        _ readings: [Reading], _ books: [Book], audio: Set<Int64> = [], marks: [Date?] = [],
        goal: ReadingGoal? = nil, of who: ReadingsOf = .owner
    ) -> [Badge: EarnedBadge] {
        Badges.earned(
            readings: readings, books: Dictionary(uniqueKeysWithValues: books.map { ($0.id!, $0) }),
            audioBookIds: audio, markDates: marks, goal: goal, of: who, calendar: calendar)
    }

    private func progress(
        _ readings: [Reading], _ books: [Book], audio: Set<Int64> = [], marks: [Date?] = [],
        goal: ReadingGoal? = nil, year: Int
    ) -> [Badge: BadgeProgress] {
        Badges.progress(
            readings: readings, books: Dictionary(uniqueKeysWithValues: books.map { ($0.id!, $0) }),
            audioBookIds: audio, markDates: marks, goal: goal, of: .owner, year: year, calendar: calendar)
    }

    @Test func theElevenAreGleemansThatReadingsCanEarn() {
        #expect(Badge.allCases.map(\.name) == [
            "First Book", "Ten Books", "Long Haul", "Whole Series", "100 Hours", "Goal Met", "Marginalia",
            "Many Voices", "New Year", "Christmas", "Re-reader",
        ])
        #expect(Badge.allCases.filter(\.hidden) == [.manyVoices, .newYear, .christmas])
        #expect(Badge.marginalia.line == "100 highlights or notes")
    }

    @Test func nothingReadEarnsNothing() {
        #expect(earned([], [book(1)]).isEmpty)
    }

    @Test func theFirstBookIsTheFirstFinished() throws {
        let books = [book(1), book(2)]
        let got = earned([reading(1, book: 2, day(2024, 5, 1)), reading(2, book: 1, day(2023, 3, 12))], books)
        let first = try #require(got[.firstBook])
        #expect(first.on == day(2023, 3, 12))
        #expect(first.bookId == 1)
    }

    @Test func aBookWithNoDateStillEarnsFirstBookWithNoDate() throws {
        let got = earned([reading(1, book: 1, nil)], [book(1)])
        #expect(try #require(got[.firstBook]).on == nil)
    }

    @Test func tenBooksIsTenInOneYearOnTheTenthsDay() throws {
        let books = (1...12).map { book(Int64($0)) }
        // Nine in 2025 and the tenth in 2026 is not ten in one year.
        var readings = (1...9).map { reading(Int64($0), book: Int64($0), day(2025, 3, $0)) }
        readings.append(reading(10, book: 10, day(2026, 1, 2)))
        #expect(earned(readings, books)[.tenBooks] == nil)
        readings.append(reading(11, book: 11, day(2025, 11, 30)))
        #expect(try #require(earned(readings, books)[.tenBooks]).on == day(2025, 11, 30))
    }

    @Test func longHaulIsAnAudiobookOfTwentyHours() throws {
        let books = [book(1, hours: 19.5), book(2, hours: 21), book(3, hours: 30)]
        let readings = [reading(1, book: 1, day(2024, 1, 1)), reading(2, book: 2, day(2024, 2, 1))]
        #expect(earned(readings, books, audio: [1]).isEmpty == false)
        #expect(earned(readings, books, audio: [1])[.longHaul] == nil)
        let long = try #require(earned(readings, books, audio: [1, 2])[.longHaul])
        #expect(long.bookId == 2)
        #expect(long.on == day(2024, 2, 1))
    }

    @Test func wholeSeriesNeedsEveryBookTheLibraryHoldsOfIt() throws {
        let books = [
            book(1, series: "The Expanse"), book(2, series: "The Expanse"), book(3, series: "the expanse "),
            book(4, series: "Alone"),
        ]
        var readings = [reading(1, book: 1, day(2024, 1, 1)), reading(2, book: 2, day(2024, 6, 1)),
                        reading(3, book: 4, day(2024, 2, 1))]
        // A series of one book is no series, and two of three is not the whole.
        #expect(earned(readings, books)[.wholeSeries] == nil)
        readings.append(reading(4, book: 3, day(2025, 2, 3)))
        let whole = try #require(earned(readings, books)[.wholeSeries])
        #expect(whole.series == "The Expanse")
        #expect(whole.on == day(2025, 2, 3))
    }

    @Test func hundredHoursIsOnTheReadingThatPassesIt() throws {
        let books = (1...5).map { book(Int64($0), hours: 30) }
        let audio = Set(books.map { $0.id! })
        let readings = (1...4).map { reading(Int64($0), book: Int64($0), day(2026, $0, 1)) }
        #expect(try #require(earned(readings, books, audio: audio)[.hundredHours]).on == day(2026, 4, 1))
        #expect(earned(Array(readings.prefix(3)), books, audio: audio)[.hundredHours] == nil)
        // Ebooks have no hours.
        #expect(earned(readings, books)[.hundredHours] == nil)
    }

    @Test func marginaliaIsAHundredMarks() throws {
        let marks: [Date?] = (0..<99).map { day(2025, 1, 1).addingTimeInterval(Double($0) * 86_400) }
        #expect(earned([], [], marks: marks)[.marginalia] == nil)
        let more = marks + [nil, day(2026, 5, 5)]
        #expect(try #require(earned([], [], marks: more)[.marginalia]).on == day(2026, 5, 5))
    }

    @Test func manyVoicesIsFiveNarratorsFinished() throws {
        let books = [book(1, narrators: ["A", "B"]), book(2, narrators: ["B"]), book(3, narrators: ["C", "D"]),
                     book(4, narrators: ["E"])]
        let readings = (1...4).map { reading(Int64($0), book: Int64($0), day(2026, $0, 1)) }
        #expect(try #require(earned(readings, books)[.manyVoices]).on == day(2026, 4, 1))
        #expect(earned(Array(readings.prefix(3)), books)[.manyVoices] == nil)
    }

    @Test func newYearIsABookFinishedOnTheFirstOfJanuary() throws {
        #expect(earned([reading(1, book: 1, day(2026, 1, 2))], [book(1)])[.newYear] == nil)
        #expect(try #require(earned([reading(1, book: 1, day(2026, 1, 1))], [book(1)])[.newYear]).on == day(2026, 1, 1))
    }

    @Test func christmasIsABookFinishedOnThe25thOfDecember() throws {
        #expect(earned([reading(1, book: 1, day(2025, 12, 24))], [book(1)])[.christmas] == nil)
        #expect(earned([reading(1, book: 1, day(2025, 11, 25))], [book(1)])[.christmas] == nil)
        #expect(try #require(earned([reading(1, book: 1, day(2025, 12, 25))], [book(1)])[.christmas]).on == day(2025, 12, 25))
    }

    @Test func reReaderIsTheSameBookFinishedTwice() throws {
        let books = [book(1), book(2)]
        let first = reading(1, book: 1, day(2024, 1, 1))
        #expect(earned([first, reading(2, book: 2, day(2025, 1, 1))], books)[.reReader] == nil)
        // Two apps that date one finish a day apart, or one with no date, are not a second time.
        #expect(earned([first, reading(2, book: 1, day(2024, 1, 2)), reading(3, book: 1, nil)], books)[.reReader] == nil)
        // Someone else's reading is theirs.
        #expect(earned([first, reading(2, book: 1, day(2025, 1, 1), by: 7)], books)[.reReader] == nil)
        let again = try #require(earned([first, reading(2, book: 1, day(2024, 1, 2)), reading(3, book: 1, day(2025, 6, 1))], books)[.reReader])
        #expect(again.on == day(2025, 6, 1))
        #expect(again.bookId == 1)
    }

    @Test func goalMetCountsFromTheYearTheGoalWasSet() throws {
        let books = (1...6).map { book(Int64($0)) }
        let readings = (1...3).map { reading(Int64($0), book: Int64($0), day(2025, $0, 1)) }
            + (4...6).map { reading(Int64($0), book: Int64($0), day(2026, $0, 1)) }
        // Three a year would have met it in 2025, before it was set.
        let goal = ReadingGoal(books: 3, since: 2026)
        #expect(try #require(earned(readings, books, goal: goal)[.goalMet]).on == day(2026, 6, 1))
        #expect(earned(Array(readings.prefix(5)), books, goal: goal)[.goalMet] == nil)
        #expect(earned(readings, books)[.goalMet] == nil)
    }

    @Test func eachPersonHasTheirOwn() {
        let books = [book(1), book(2)]
        let readings = [reading(1, book: 1, day(2026, 1, 1), by: 7)]
        #expect(earned(readings, books)[.firstBook] == nil)
        #expect(earned(readings, books, of: .patron(7))[.firstBook] != nil)
    }

    @Test func theOwnersReadingsOfABookMarkedUnreadDoNotCount() {
        let readings = [reading(1, book: 1, day(2026, 1, 1))]
        #expect(earned(readings, [book(1, status: .unread)]).isEmpty)
    }

    @Test func progressIsShownForWhatIsNotEarned() throws {
        let books = (1...4).map { book(Int64($0), hours: 10) }
        let readings = (1...4).map { reading(Int64($0), book: Int64($0), day(2026, $0, 1)) }
        let got = progress(readings, books, audio: [1, 2, 3, 4], marks: Array(repeating: nil, count: 62),
                           goal: ReadingGoal(books: 24, since: 2026), year: 2026)
        #expect(got[.tenBooks] == BadgeProgress(done: 4, needed: 10))
        #expect(got[.marginalia] == BadgeProgress(done: 62, needed: 100))
        #expect(got[.goalMet] == BadgeProgress(done: 4, needed: 24))
        #expect(got[.hundredHours] == BadgeProgress(done: 40, needed: 100))
        // What is earned has no progress, and nor have the ones with no count to show.
        #expect(got[.firstBook] == nil)
        #expect(got[.longHaul] == nil)
        #expect(progress([], [], year: 2026)[.goalMet] == nil)
    }
}

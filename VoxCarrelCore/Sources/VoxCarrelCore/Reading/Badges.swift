import Foundation

/// Things worth noticing about what someone has read, as Gleeman has them: the eleven of
/// Gleeman's that readings can earn. The rest need a player, which VoxCarrel has not got.
public enum Badge: String, CaseIterable, Codable, Sendable {
    case firstBook, tenBooks, longHaul, wholeSeries, hundredHours, goalMet, marginalia
    case manyVoices, newYear, christmas, reReader

    public var name: String {
        switch self {
        case .firstBook: "First Book"
        case .tenBooks: "Ten Books"
        case .longHaul: "Long Haul"
        case .wholeSeries: "Whole Series"
        case .hundredHours: "100 Hours"
        case .goalMet: "Goal Met"
        case .marginalia: "Marginalia"
        case .manyVoices: "Many Voices"
        case .newYear: "New Year"
        case .christmas: "Christmas"
        case .reReader: "Re-reader"
        }
    }

    /// What earns it, in a few words.
    public var line: String {
        switch self {
        case .firstBook: "Finished one"
        case .tenBooks: "In one year"
        case .longHaul: "A 20 hour book"
        case .wholeSeries: "Every book in one"
        case .hundredHours: "100 hours listened"
        case .goalMet: "The year's book goal"
        case .marginalia: "100 highlights or notes"
        case .manyVoices: "5 narrators, finished"
        case .newYear: "Finished on 1 January"
        case .christmas: "Finished on 25 December"
        case .reReader: "The same book, twice"
        }
    }

    /// Not shown until earned.
    public var hidden: Bool { self == .manyVoices || self == .newYear || self == .christmas }
}

/// A badge someone has, and what earned it.
public struct EarnedBadge: Equatable, Sendable {
    public var badge: Badge
    /// The day of the reading or mark that earned it; nil when that one has no date.
    public var on: Date?
    /// The book that earned it, for First Book, Long Haul and Re-reader.
    public var bookId: Int64?
    /// The series, for Whole Series.
    public var series: String?

    public init(badge: Badge, on: Date?, bookId: Int64? = nil, series: String? = nil) {
        self.badge = badge
        self.on = on
        self.bookId = bookId
        self.series = series
    }
}

/// How far someone is towards a badge they have not got.
public struct BadgeProgress: Equatable, Sendable {
    public var done: Double
    public var needed: Double

    public init(done: Double, needed: Double) {
        self.done = done
        self.needed = needed
    }

    public var fraction: Double { needed > 0 ? min(1, done / needed) : 0 }
}

/// A person's goal: so many books a year, counted for Goal Met from the year it was set.
public struct ReadingGoal: Codable, Equatable, Sendable {
    public var books: Int
    public var since: Int

    public init(books: Int, since: Int) {
        self.books = books
        self.since = since
    }
}

public enum Badges {
    static let tenBooks = 10
    static let longHaulHours = 20.0
    static let hundredHours = 100.0
    static let marginalia = 100
    static let manyVoices = 5
    /// Closer together than this, two readings of a book are one finish that two apps dated apart.
    static let daysBetweenReadings = 7

    /// The badges `who` has, from their readings (counted as the reading figures count
    /// them), the books, and the dates of their marks. `books` is the whole library:
    /// Whole Series asks which books a series has.
    public static func earned(
        readings: [Reading], books: [Int64: Book], audioBookIds: Set<Int64>, markDates: [Date?],
        goal: ReadingGoal?, of who: ReadingsOf, calendar: Calendar = .current
    ) -> [Badge: EarnedBadge] {
        let ordered = inOrder(ReadingFigures.counted(readings, books: books, of: who, calendar: calendar))
        var got: [Badge: EarnedBadge] = [:]
        func give(_ badge: Badge, _ date: Date?, book: Int64? = nil, series: String? = nil) {
            if got[badge] == nil { got[badge] = EarnedBadge(badge: badge, on: date, bookId: book, series: series) }
        }

        var perYear: [Int: Int] = [:]
        var hours = 0.0
        var narrators: Set<String> = []
        var firstFinish: [Int64: Date] = [:]
        for reading in ordered {
            guard let book = books[reading.bookId] else { continue }
            give(.firstBook, reading.finished, book: reading.bookId)
            if let finished = reading.finished {
                let year = calendar.component(.year, from: finished)
                perYear[year, default: 0] += 1
                if perYear[year] == tenBooks { give(.tenBooks, finished) }
                if let goal, year >= goal.since, goal.books > 0, perYear[year] == goal.books { give(.goalMet, finished) }
                let parts = calendar.dateComponents([.month, .day], from: finished)
                if parts.month == 1, parts.day == 1 { give(.newYear, finished) }
                if parts.month == 12, parts.day == 25 { give(.christmas, finished) }
                if let before = firstFinish[reading.bookId] {
                    let days = calendar.dateComponents([.day], from: before, to: finished).day ?? 0
                    if days >= daysBetweenReadings { give(.reReader, finished, book: reading.bookId) }
                } else {
                    firstFinish[reading.bookId] = finished
                }
            }
            if let length = audioHours(of: book, audioBookIds) {
                if length >= longHaulHours { give(.longHaul, reading.finished, book: reading.bookId) }
                hours += length
                if hours >= hundredHours { give(.hundredHours, reading.finished) }
            }
            narrators.formUnion(book.narrators.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
            if narrators.count >= manyVoices { give(.manyVoices, reading.finished) }
        }

        if let whole = wholeSeries(ordered, books: books) { give(.wholeSeries, whole.on, series: whole.series) }
        let marks = inOrder(markDates)
        if marks.count >= marginalia { give(.marginalia, marks[marginalia - 1]) }
        return got
    }

    /// How far `who` is towards the badges they have not got that have a count to show:
    /// First Book, Ten Books and Goal Met in `year`, 100 Hours, Marginalia.
    public static func progress(
        readings: [Reading], books: [Int64: Book], audioBookIds: Set<Int64>, markDates: [Date?],
        goal: ReadingGoal?, of who: ReadingsOf, year: Int, calendar: Calendar = .current
    ) -> [Badge: BadgeProgress] {
        let earned = earned(
            readings: readings, books: books, audioBookIds: audioBookIds, markDates: markDates, goal: goal, of: who,
            calendar: calendar)
        let counted = ReadingFigures.counted(readings, books: books, of: who, calendar: calendar)
        let inYear = counted.filter { $0.finished.map { calendar.component(.year, from: $0) } == year }.count
        let hours = counted.compactMap { books[$0.bookId].flatMap { audioHours(of: $0, audioBookIds) } }.reduce(0, +)
        var all: [Badge: BadgeProgress] = [
            .firstBook: BadgeProgress(done: Double(min(counted.count, 1)), needed: 1),
            .tenBooks: BadgeProgress(done: Double(inYear), needed: Double(tenBooks)),
            .hundredHours: BadgeProgress(done: hours.rounded(), needed: hundredHours),
            .marginalia: BadgeProgress(done: Double(markDates.count), needed: Double(marginalia)),
        ]
        if let goal, goal.books > 0 { all[.goalMet] = BadgeProgress(done: Double(inYear), needed: Double(goal.books)) }
        return all.filter { earned[$0.key] == nil }
    }

    /// The hours of a book counted as listened, as the reading figures count them: an
    /// audiobook with a length.
    static func audioHours(of book: Book, _ audioBookIds: Set<Int64>) -> Double? {
        guard let id = book.id, audioBookIds.contains(id) || book.externalCopies.contains(where: { $0.form == .audio }),
            let seconds = book.durationSeconds
        else { return nil }
        return seconds / 3600
    }

    /// The first series of two or more books in the library whose every book has been
    /// read, on the day the last of them first was.
    private static func wholeSeries(_ ordered: [Reading], books: [Int64: Book]) -> (series: String, on: Date?)? {
        func key(_ name: String) -> String { SeriesName.key(name) ?? "" }
        var members: [String: (name: String, ids: Set<Int64>)] = [:]
        // By id, so a series is named as its oldest book names it.
        for (id, book) in books.sorted(by: { $0.key < $1.key }) {
            guard let name = book.series, !key(name).isEmpty else { continue }
            members[key(name), default: (name.trimmingCharacters(in: .whitespaces), [])].ids.insert(id)
        }
        var read: Set<Int64> = []
        var done: Set<String> = []
        for reading in ordered {
            guard read.insert(reading.bookId).inserted, let name = books[reading.bookId]?.series else { continue }
            let series = key(name)
            guard let group = members[series], group.ids.count >= 2, !done.contains(series), group.ids.isSubset(of: read)
            else { continue }
            done.insert(series)
            return (group.name, reading.finished)
        }
        return nil
    }

    /// Dated first, oldest first; the undated after, as given.
    private static func inOrder(_ readings: [Reading]) -> [Reading] {
        readings.filter { $0.finished != nil }.sorted { ($0.finished!, $0.id) < ($1.finished!, $1.id) }
            + readings.filter { $0.finished == nil }
    }

    private static func inOrder(_ dates: [Date?]) -> [Date?] {
        dates.compactMap { $0 }.sorted().map { Optional($0) } + dates.filter { $0 == nil }
    }
}

import Foundation

/// A name with the books behind it: "Mysteries, 9".
public struct Counted: Equatable, Sendable {
    public var name: String
    /// In reading figures this counts readings (a re-read counts twice), while `bookIds`
    /// lists each book once. In library figures it counts books.
    public var books: Int
    /// The books it rests on, each once, in the order they were first met.
    public var bookIds: [Int64]

    public init(name: String, books: Int, bookIds: [Int64]) {
        self.name = name
        self.books = books
        self.bookIds = bookIds
    }

    /// Most books first; those with as many by name.
    fileprivate static func ranked(_ groups: [String: Tally]) -> [Counted] {
        groups.map { Counted(name: $0.value.shown ?? $0.key, books: $0.value.readings, bookIds: $0.value.bookIds) }
            .sorted { a, b in
                a.books != b.books ? a.books > b.books : a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    /// What a group has so far: the readings, and the books they are of, each once.
    struct Tally {
        var readings = 0
        var bookIds: [Int64] = []
        private var listed: Set<Int64> = []

        /// The spellings of a group kept under a key, and how often each was met.
        private var spellings: [String: Int] = [:]

        mutating func add(_ id: Int64, named name: String? = nil) {
            readings += 1
            if listed.insert(id).inserted { bookIds.append(id) }
            if let name { spellings[name, default: 0] += 1 }
        }

        /// The spelling met most often, and of those the first alphabetically; nil when
        /// the group is kept under its own name.
        var shown: String? {
            spellings.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key
        }
    }
}

/// A total of hours or of pages, and how many readings it rests on, so that no figure
/// claims more than it knows.
public struct Measure: Equatable, Sendable {
    public var total: Double
    public var fromBooks: Int

    public init(total: Double = 0, fromBooks: Int = 0) {
        self.total = total
        self.fromBooks = fromBooks
    }
}

/// How many books were read in one year.
public struct YearCount: Equatable, Sendable {
    public var year: Int
    public var books: Int

    public init(year: Int, books: Int) {
        self.year = year
        self.books = books
    }
}

/// Whose readings figures are made from.
public enum ReadingsOf: Hashable, Sendable {
    case owner, patron(Int64), everyone

    /// Whether `reading` is one of the readings this choice covers; `.owner` holds those with no person.
    public func holds(_ reading: Reading) -> Bool {
        switch self {
        case .owner: reading.patronId == nil
        case .patron(let id): reading.patronId == id
        case .everyone: true
        }
    }
}

/// What was read, for one year or for all time. Worked out from the readings and the
/// books alone, so every page that shows it shows the same sums.
public struct ReadingFigures: Equatable, Sendable {
    /// The year these figures are for; nil for all time.
    public var year: Int?
    /// The readings counted: a book read twice is two.
    public var books = 0
    /// A reading counts as hours when its book has an audio form and a length; as pages
    /// when it has no audio form and has a page count; else as a book only.
    public var hours = Measure()
    public var pages = Measure()
    /// The books behind `hours` and behind `pages`, each once, in the order first counted.
    public var hoursBookIds: [Int64] = []
    public var pagesBookIds: [Int64] = []
    /// Twelve values, January first; empty for all time.
    public var byMonth: [Int] = []
    /// Oldest year first; for all time only.
    public var byYear: [YearCount] = []
    /// Most books first, those with as many by name.
    public var byGenre: [Counted] = []
    public var byAuthor: [Counted] = []
    public var byNarrator: [Counted] = []
    public var byForm: [Counted] = []
    /// The books with the longest and the shortest reading: among the books measured in
    /// hours when any reading is, else among those measured in pages. `shortest` is nil
    /// when it would be the same book as `longest`.
    public var longest: Int64?
    public var shortest: Int64?
    /// The rated books, the highest rating first and the latest finished first among those.
    /// Empty when none is rated.
    public var highestRated: [Int64] = []
    public var fiveStar = 0
    /// Readings whose date is not known; for all time only.
    public var withNoDate = 0
    /// The readings counted.
    public var readingIds: [Int64] = []

    public static let audiobookForm = "Audiobook"
    public static let ebookForm = "Ebook"
    public static let comicForm = "Comic"

    /// Whether the readings of a book count in reading figures: not while it is marked
    /// unread.
    public static func countsReadings(of book: Book) -> Bool {
        book.readStatus != .unread
    }

    /// The readings that count, in the order given: those of books in `books` whose
    /// readings count (`countsReadings(of:)`), and of those at most one a book on one day,
    /// the first. A reading whose date is not known has no day, and each one counts.
    ///
    /// Only the readings `who` holds are kept. Whether a book is marked unread is the
    /// owner's word, so it hides the owner's readings only; and the one a book on one day
    /// is within one person.
    public static func counted(
        _ readings: [Reading], books: [Int64: Book], of who: ReadingsOf = .owner, calendar: Calendar = .current
    ) -> [Reading] {
        var days: Set<String> = []
        return readings.filter { reading in
            guard who.holds(reading), let book = books[reading.bookId] else { return false }
            if reading.patronId == nil, !countsReadings(of: book) { return false }
            guard let finished = reading.finished else { return true }
            let parts = calendar.dateComponents([.year, .month, .day], from: finished)
            let person = reading.patronId.map(String.init) ?? "owner"
            return days.insert(
                "\(person) \(reading.bookId) \(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)").inserted
        }
    }

    /// The figures for `year`, or for all time when it is nil.
    ///
    /// Only the readings `counted(_:books:of:calendar:)` keeps are counted: not those of a
    /// book that is not in `books` or is marked unread, nor a second one of
    /// a book on one day. A reading with no known date counts in all time only. `Book` does not say which
    /// files it has, so `audioBookIds` names the books with an audio file; a book whose
    /// copies hold an audio form counts as audio as well. A book with no audio is an
    /// ebook here, unless `comicBookIds` names it a comic. A comic counts as pages, never hours.
    public static func make(
        year: Int?, readings: [Reading], books: [Int64: Book], audioBookIds: Set<Int64>,
        comicBookIds: Set<Int64>,
        of who: ReadingsOf = .owner,
        calendar: Calendar = .current
    ) -> ReadingFigures {
        var figures = ReadingFigures(year: year)
        if year != nil { figures.byMonth = Array(repeating: 0, count: 12) }

        var genres: [String: Counted.Tally] = [:]
        var authors: [String: Counted.Tally] = [:]
        var narrators: [String: Counted.Tally] = [:]
        var forms: [String: Counted.Tally] = [:]
        var perYear: [Int: Int] = [:]
        var seen: Set<Int64> = []
        var hourLengths: [(length: Double, id: Int64)] = []
        var pageLengths: [(length: Double, id: Int64)] = []
        var hoursBooks = Counted.Tally(), pagesBooks = Counted.Tally()
        var rated: [(rating: Int, finished: Date?, readingId: Int64, bookId: Int64)] = []

        func distinct(_ names: [String]) -> [String] {
            var listed: Set<String> = []
            return names.filter { listed.insert($0).inserted }
        }

        func add(_ name: String, _ id: Int64, to groups: inout [String: Counted.Tally]) {
            groups[name, default: Counted.Tally()].add(id)
        }

        for reading in counted(readings, books: books, of: who, calendar: calendar) {
            guard let book = books[reading.bookId] else { continue }
            var month: Int?
            if let finished = reading.finished {
                let parts = calendar.dateComponents([.year, .month], from: finished)
                if let year, parts.year != year { continue }
                month = parts.month
                if year == nil, let readYear = parts.year { perYear[readYear, default: 0] += 1 }
            } else {
                // Without a date it belongs to no year.
                if year != nil { continue }
                figures.withNoDate += 1
            }
            let id = reading.bookId
            figures.books += 1
            figures.readingIds.append(reading.id)
            if let month, year != nil { figures.byMonth[month - 1] += 1 }

            let isAudio = audioBookIds.contains(id) || book.externalCopies.contains { $0.form == .audio }
            let isComic = !isAudio && comicBookIds.contains(id)
            if isAudio, let seconds = book.durationSeconds {
                figures.hours.total += seconds / 3600
                figures.hours.fromBooks += 1
                hourLengths.append((seconds / 3600, id))
                hoursBooks.add(id)
            } else if !isAudio, let count = book.pageCount {
                figures.pages.total += Double(count)
                figures.pages.fromBooks += 1
                pageLengths.append((Double(count), id))
                pagesBooks.add(id)
            }

            if let genre = book.genres.first { genres[GenreName.key(genre), default: Counted.Tally()].add(id, named: GenreName.tidied(genre)) }
            for author in distinct(book.authors) { add(author, id, to: &authors) }
            for narrator in distinct(book.narrators) { add(narrator, id, to: &narrators) }
            let form = isAudio ? audiobookForm : isComic ? comicForm : ebookForm
            add(form, id, to: &forms)
            // Ratings are the owner's, so only the owner's readings carry them.
            if reading.patronId == nil, book.rating == 5 { figures.fiveStar += 1 }
            if reading.patronId == nil, book.rating > 0 { rated.append((book.rating, reading.finished, reading.id, id)) }
            seen.insert(id)
        }

        figures.hoursBookIds = hoursBooks.bookIds
        figures.pagesBookIds = pagesBooks.bookIds
        figures.byYear = perYear.map { YearCount(year: $0.key, books: $0.value) }.sorted { $0.year < $1.year }
        figures.byGenre = Counted.ranked(genres)
        figures.byAuthor = Counted.ranked(authors)
        figures.byNarrator = Counted.ranked(narrators)
        figures.byForm = Counted.ranked(forms)
        let lengths = hourLengths.isEmpty ? pageLengths : hourLengths
        if let top = lengths.max(by: { $0.length < $1.length }) {
            figures.longest = top.id
            if let bottom = lengths.min(by: { $0.length < $1.length }), bottom.id != top.id {
                figures.shortest = bottom.id
            }
        }
        rated.sort {
            if $0.rating != $1.rating { return $0.rating > $1.rating }
            switch ($0.finished, $1.finished) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return $0.readingId < $1.readingId
            }
        }
        var listed: Set<Int64> = []
        figures.highestRated = rated.map(\.bookId).filter { listed.insert($0).inserted }
        return figures
    }

    /// The years that have a reading with a known date, newest first.
    public static func years(in readings: [Reading], calendar: Calendar = .current) -> [Int] {
        Set(readings.compactMap { $0.finished.map { calendar.component(.year, from: $0) } }).sorted(by: >)
    }
}

/// What the library holds, without any reading history.
public struct LibraryFigures: Equatable, Sendable {
    public var books = 0
    public var audiobooks = 0
    public var ebooks = 0
    public var comics = 0
    public var series = 0
    public var authors = 0
    public var hours = 0.0
    public var unread = 0
    /// The books given up on.
    public var notFinished = 0
    /// By each book's main genre, most first.
    public var byGenre: [Counted] = []
    /// By the names of the formats of the books' files; a book with files of two formats is in both.
    public var byFormat: [Counted] = []
    public var mostHeldAuthor: Counted?
    /// The book with the greatest length.
    public var longest: Int64?
    /// The year the earliest book was added.
    public var since: Int?
    /// The size of the books' files on disk, in bytes.
    public var bytes: Int64 = 0

    /// The figures for owned books. `formats` gives, for each book, the names of the
    /// formats of its files ("m4b", "epub"), and `bytes` the size of its files on disk.
    ///
    /// Audiobooks, ebooks and comics are counted as the sidebar's lists of them are, so
    /// that each figure is the list it opens: `audioBookIds` the books with an audio file
    /// or copy, `ebookBookIds` those with an ebook file or copy, and `comicBookIds` those
    /// whose ebooks are all comics. A book with both forms is in both counts.
    public static func make(
        books: [Book], formats: [Int64: Set<String>], bytes: [Int64: Int64] = [:],
        audioBookIds: Set<Int64>, ebookBookIds: Set<Int64>,
        comicBookIds: Set<Int64>, calendar: Calendar = .current
    ) -> LibraryFigures {
        var figures = LibraryFigures()
        var genres: [String: Counted.Tally] = [:]
        var byFormat: [String: Counted.Tally] = [:]
        var authors: [String: Counted.Tally] = [:]
        var series: Set<String> = []
        var longest: (seconds: Double, id: Int64)?
        var earliest: Date?

        for book in books {
            guard let id = book.id else { continue }
            figures.books += 1
            let names = formats[id] ?? []
            figures.bytes += bytes[id] ?? 0
            if audioBookIds.contains(id) { figures.audiobooks += 1 }
            if ebookBookIds.contains(id) {
                if comicBookIds.contains(id) { figures.comics += 1 } else { figures.ebooks += 1 }
            }
            for name in names { byFormat[name, default: Counted.Tally()].add(id) }
            if let genre = book.genres.first { genres[GenreName.key(genre), default: Counted.Tally()].add(id, named: GenreName.tidied(genre)) }
            for author in Set(book.authors) { authors[author, default: Counted.Tally()].add(id) }
            if let name = SeriesName.key(book.series) { series.insert(name) }
            if let seconds = book.durationSeconds {
                figures.hours += seconds / 3600
                if longest == nil || seconds > longest!.seconds { longest = (seconds, id) }
            }
            if book.readStatus == .unread { figures.unread += 1 }
            if book.readStatus == .didNotFinish { figures.notFinished += 1 }
            if earliest == nil || book.dateAdded < earliest! { earliest = book.dateAdded }
        }
        figures.series = series.count
        figures.authors = authors.count
        figures.byGenre = Counted.ranked(genres)
        figures.byFormat = Counted.ranked(byFormat)
        figures.mostHeldAuthor = Counted.ranked(authors).first
        figures.longest = longest?.id
        figures.since = earliest.map { calendar.component(.year, from: $0) }
        return figures
    }
}

/// A day with so many readings that they were most likely marked in one go.
public struct CrowdedDay: Equatable, Sendable {
    public var day: Date
    public var readingIds: [Int64]

    public init(day: Date, readingIds: [Int64]) {
        self.day = day
        self.readingIds = readingIds
    }
}

public enum CrowdedDays {
    /// The days with more than `threshold` readings that were recovered or seen, rather
    /// than given a date by their source or by hand, oldest day first.
    public static func find(
        in readings: [Reading], moreThan threshold: Int = 5, calendar: Calendar = .current
    ) -> [CrowdedDay] {
        var days: [Date: [Int64]] = [:]
        for reading in readings where reading.basis == .recovered || reading.basis == .seen {
            guard let finished = reading.finished else { continue }
            days[calendar.startOfDay(for: finished), default: []].append(reading.id)
        }
        return days.filter { $0.value.count > threshold }
            .map { CrowdedDay(day: $0.key, readingIds: $0.value) }
            .sorted { $0.day < $1.day }
    }
}

import Foundation
import VoxCarrelCore

/// What a library card shows, as plain values: the words and numbers on it, worked out
/// from the figures. The card is drawn from this and from nothing else.
public struct LibraryCardContent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case year(Int), library }

    /// One line of the list: a date, a title and an author with a rating; or a label and
    /// what it says.
    public struct Row: Equatable, Sendable {
        public var left: String
        public var middle: String
        public var right: String
        public var stars: Int

        public init(left: String, middle: String, right: String, stars: Int) {
            self.left = left
            self.middle = middle
            self.right = right
            self.stars = stars
        }
    }

    /// A line of the box of totals: "HOURS ..... 318".
    public struct BoxLine: Equatable, Sendable {
        public var label: String
        public var value: String

        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    /// A bar of the small chart, with its letters beneath.
    public struct Bar: Equatable, Sendable {
        public var label: String
        public var value: Int

        public init(label: String, value: Int) {
            self.label = label
            self.value = value
        }
    }

    /// What the person has chosen to change.
    public struct Choices: Equatable, Sendable {
        /// The person's own five covers, else the rule.
        public var covers: [Int64]? = nil
        /// Box labels to leave out, and "titles" for the list of titles.
        public var hidden: Set<String> = []

        public init(covers: [Int64]? = nil, hidden: Set<String> = []) {
            self.covers = covers
            self.hidden = hidden
        }
    }

    public var kind: Kind
    /// "LIBRARY CARD · 2026", "LIBRARY CARD · 2026 · MAYA" or "LIBRARY CARD · MY LIBRARY".
    public var title: String
    /// Up to five.
    public var coverBookIds: [Int64]
    /// At most nine.
    public var rows: [Row]
    /// "and 33 more".
    public var more: String?
    public var box: [BoxLine]
    public var bars: [Bar]
    /// "42 READ" or "EST. 2026"; nil when there is no year to state, and the card has no stamp.
    public var stamp: String?

    /// The key in `Choices.hidden` that leaves out the list of titles.
    public static let titlesKey = "titles"
    /// The key in `Choices.hidden` that leaves the person's name off the title.
    public static let nameKey = "name"
    static let coverCount = 5
    static let rowCount = 9

    /// The card for one year. Only the readings the figures count are on it
    /// (`ReadingFigures.counted`), those of `who`: a reading with no known date is on no year's card.
    ///
    /// Its covers are the five highest rated books of the year, and when fewer than five
    /// are rated, the latest read of the others after them. Ratings are the owner's, so a
    /// row shows a book's stars for the owner's reading only. A `name` goes at the end of
    /// the title unless `nameKey` is hidden.
    public static func year(
        _ year: Int, figures: ReadingFigures, readings: [Reading], books: [Int64: Book],
        of who: ReadingsOf = .owner, name: String? = nil, choices: Choices = .init(), calendar: Calendar = .current
    ) -> LibraryCardContent {
        let counted = ReadingFigures.counted(readings, books: books, of: who, calendar: calendar)
            .compactMap { reading -> (reading: Reading, finished: Date, book: Book)? in
                guard let finished = reading.finished, let book = books[reading.bookId],
                    calendar.component(.year, from: finished) == year
                else { return nil }
                return (reading, finished, book)
            }
            .sorted { $0.finished != $1.finished ? $0.finished < $1.finished : $0.reading.id < $1.reading.id }

        var covers = choices.covers.map { Array($0.prefix(coverCount)) }
        if covers == nil {
            var listed: Set<Int64> = []
            let ids = (figures.highestRated + counted.reversed().map(\.reading.bookId))
                .filter { listed.insert($0).inserted }
            covers = Array(ids.prefix(coverCount))
        }

        var rows: [Row] = []
        var more: String?
        if !choices.hidden.contains(titlesKey) {
            rows = counted.prefix(rowCount).map { item in
                Row(
                    left: dayAndMonth(item.finished, calendar: calendar), middle: item.book.title,
                    right: item.book.authors.first.map(familyName) ?? "",
                    stars: item.reading.patronId == nil ? item.book.rating : 0)
            }
            if counted.count > rowCount { more = "and \(counted.count - rowCount) more" }
        }

        var box: [BoxLine] = []
        func add(_ label: String, _ value: Int) {
            if value != 0, !choices.hidden.contains(label) { box.append(BoxLine(label: label, value: grouped(value))) }
        }
        add("BOOKS", figures.books)
        add("HOURS", whole(figures.hours.total))
        add("PAGES", whole(figures.pages.total))
        add("FIVE STARS", figures.fiveStar)

        let months = figures.byMonth.count == 12 ? figures.byMonth : Array(repeating: 0, count: 12)
        let bars = zip(monthLetters, months).map { Bar(label: $0, value: $1) }

        var title = "LIBRARY CARD · \(year)"
        if let name, !choices.hidden.contains(nameKey) { title += " · \(name.uppercased())" }

        return LibraryCardContent(
            kind: .year(year), title: title, coverBookIds: covers ?? [], rows: rows,
            more: more, box: box, bars: bars, stamp: "\(grouped(figures.books)) READ")
    }

    /// The card for the library. Without chosen covers it shows five of its books picked
    /// by `seed`: the same seed and the same books give the same five.
    public static func library(
        figures: LibraryFigures, books: [Int64: Book], choices: Choices = .init(), shuffle seed: UInt64 = 0
    ) -> LibraryCardContent {
        let covers: [Int64]
        if let chosen = choices.covers {
            covers = Array(chosen.prefix(coverCount))
        } else {
            var generator = SeededGenerator(seed: seed)
            covers = Array(books.keys.sorted().shuffled(using: &generator).prefix(coverCount))
        }

        var rows: [Row] = []
        func line(_ label: String, _ value: String) {
            rows.append(Row(left: label, middle: value, right: "", stars: 0))
        }
        if figures.audiobooks != 0 { line("AUDIOBOOKS", grouped(figures.audiobooks)) }
        if figures.ebooks != 0 { line("EBOOKS", grouped(figures.ebooks)) }
        if figures.comics != 0 { line("COMICS", grouped(figures.comics)) }
        if let author = figures.mostHeldAuthor {
            line("MOST HELD", "\(author.name), \(grouped(author.books)) \(author.books == 1 ? "book" : "books")")
        }
        if !choices.hidden.contains(titlesKey), let id = figures.longest, let book = books[id] {
            if let seconds = book.durationSeconds {
                line("LONGEST", "\(book.title), \(grouped(whole(seconds / 3600))) h")
            } else if let pages = book.pageCount {
                line("LONGEST", "\(book.title), \(grouped(pages)) pages")
            }
        }

        var box: [BoxLine] = []
        func add(_ label: String, _ value: Int) {
            if value != 0, !choices.hidden.contains(label) { box.append(BoxLine(label: label, value: grouped(value))) }
        }
        add("BOOKS", figures.books)
        add("SERIES", figures.series)
        add("AUTHORS", figures.authors)
        add("HOURS", whole(figures.hours))
        add("UNREAD", figures.unread)

        let bars = figures.byGenre.prefix(6).map {
            Bar(label: String($0.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(3)).uppercased(), value: $0.books)
        }

        return LibraryCardContent(
            kind: .library, title: "LIBRARY CARD · MY LIBRARY", coverBookIds: covers, rows: rows, more: nil,
            box: box, bars: Array(bars), stamp: figures.since.map { "EST. \($0)" })
    }

    /// What the card says, for a screen reader: its title, its stamp and the lines of its box.
    public var spoken: String {
        ([title] + [stamp].compactMap { $0 } + box.map { "\($0.label) \($0.value)" }).joined(separator: ". ")
    }

    /// Whether the year has too few readings to make much of a card: fewer than five.
    public static func yearIsThin(_ figures: ReadingFigures) -> Bool {
        figures.books < 5
    }

    // MARK: Words

    static let monthLetters = ["J", "F", "M", "A", "M", "J", "J", "A", "S", "O", "N", "D"]
    private static let monthNames = [
        "JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC",
    ]

    /// "12 JAN", in English and capitals whatever the Mac's language.
    static func dayAndMonth(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.day, .month], from: date)
        let day = parts.day ?? 1, month = (parts.month ?? 1) - 1
        return String(format: "%02d %@", day, monthNames[min(max(month, 0), 11)])
    }

    /// The family name of "Wilkie Collins" or "Collins, Wilkie".
    static func familyName(_ author: String) -> String {
        if let comma = author.firstIndex(of: ",") {
            return author[..<comma].trimmingCharacters(in: .whitespaces)
        }
        return author.split(separator: " ").last.map(String.init) ?? author
    }

    /// A number with a comma between thousands, whatever the Mac's region.
    static func grouped(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// To the nearest whole number.
    static func whole(_ value: Double) -> Int { Int(value.rounded()) }
}

/// A generator that gives the same run of numbers for the same seed.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

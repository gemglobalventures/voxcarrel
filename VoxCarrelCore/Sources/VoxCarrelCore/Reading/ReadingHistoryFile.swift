import Foundation

/// One book of a reading history exported from Goodreads or StoryGraph.
public struct ReadingHistoryItem: Equatable, Sendable {
    /// `unknown` is a shelf of the person's own making, which says nothing VoxCarrel
    /// can use: such a row is listed as left out.
    public enum Shelf: Sendable { case read, reading, wanted, didNotFinish, unknown }

    public var title: String
    public var authors: [String]
    public var isbn: String?
    public var series: String?
    public var seriesNumber: String?
    /// Audio or ebook, when the binding or format says; nil for print and for anything else.
    public var form: FileRole?
    public var pageCount: Int?
    public var shelf: Shelf
    /// The days it was finished that the export gives, oldest first.
    public var readOn: [Date]
    /// How many times the export says it was read: at least `readOn.count`.
    public var timesRead: Int
    public var started: Date?
    /// 0 for none, else 1 to 5.
    public var rating: Int

    public init(
        title: String, authors: [String] = [], isbn: String? = nil, series: String? = nil, seriesNumber: String? = nil,
        form: FileRole? = nil, pageCount: Int? = nil, shelf: Shelf, readOn: [Date] = [], timesRead: Int = 0,
        started: Date? = nil, rating: Int = 0
    ) {
        self.title = title
        self.authors = authors
        self.isbn = isbn
        self.series = series
        self.seriesNumber = seriesNumber
        self.form = form
        self.pageCount = pageCount
        self.shelf = shelf
        self.readOn = readOn
        self.timesRead = max(timesRead, readOn.count)
        self.started = started
        self.rating = rating
    }
}

/// Reads an export of Goodreads or StoryGraph, saved as comma-separated text, for the
/// dates, ratings and shelves of a person's reading. The rows are read with the list
/// reader's own CSV, ISBN and series-in-title rules.
///
/// Every column heading looked for is in `Columns`, one table per source, so that they
/// can be corrected in one place. Headings are compared ignoring case and spacing.
public enum ReadingHistoryFile {
    public enum Source: String, Sendable { case goodreads = "Goodreads", storyGraph = "StoryGraph" }

    public enum Problem: Error, Equatable {
        /// Not text, or with no rows.
        case notAList
        /// A list of books, but not an export that says what was read.
        case notAReadingHistory
    }

    /// The headings of one source's export. Each is a list of headings tried in order.
    struct Columns {
        var shelf: [String]
        var title: [String]
        var authors: [String]
        var moreAuthors: [String]
        var isbn: [String]
        var form: [String]
        var pages: [String]
        var rating: [String]
        var readCount: [String]
        /// Every day read, where the export gives them.
        var datesRead: [String]
        /// The day last read, when there is no list of them.
        var lastRead: [String]
        /// The words its shelf column uses.
        var shelves: [String: ReadingHistoryItem.Shelf]
    }

    // Columns from the design, not yet checked against a real export.
    static let goodreadsColumns = Columns(
        shelf: ["exclusive shelf"], title: ["title"], authors: ["author"], moreAuthors: ["additional authors"],
        isbn: ["isbn13", "isbn"], form: ["binding"], pages: ["number of pages"], rating: ["my rating"],
        readCount: ["read count"], datesRead: [], lastRead: ["date read"],
        shelves: ["read": .read, "currently-reading": .reading, "to-read": .wanted])

    static let storyGraphColumns = Columns(
        shelf: ["read status"], title: ["title"], authors: ["authors"], moreAuthors: [],
        isbn: ["isbn/uid"], form: ["format"], pages: [], rating: ["star rating"],
        readCount: ["read count"], datesRead: ["dates read"], lastRead: ["last date read"],
        shelves: ["read": .read, "currently-reading": .reading, "to-read": .wanted, "did-not-finish": .didNotFinish])

    private static func headings(of rows: [[String]]) -> [String] {
        (rows.first ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    }

    private static func text(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private static func source(ofHeadings headings: [String]) -> Source? {
        if headings.contains(where: goodreadsColumns.shelf.contains) { return .goodreads }
        if headings.contains(where: storyGraphColumns.shelf.contains) { return .storyGraph }
        return nil
    }

    /// Which site's export this is, by its shelf column; nil for any other list.
    public static func source(of data: Data) -> Source? {
        guard let text = text(data) else { return nil }
        return source(ofHeadings: headings(of: HeldListFile.rows(of: text)))
    }

    /// The books of the export, and the 1-based numbers of the rows (not counting the
    /// headings) that could not be read: no title, or no shelf. A row with a title on a
    /// shelf not known is an item on the shelf `unknown`.
    public static func items(in data: Data) throws -> (source: Source, items: [ReadingHistoryItem], unreadable: [Int]) {
        guard let text = text(data) else { throw Problem.notAList }
        var rows = HeldListFile.rows(of: text)
        guard !rows.isEmpty else { throw Problem.notAList }
        let headings = headings(of: rows)
        rows.removeFirst()
        guard let source = source(ofHeadings: headings) else { throw Problem.notAReadingHistory }
        let columns = source == .goodreads ? goodreadsColumns : storyGraphColumns
        func index(_ names: [String]) -> Int? { names.lazy.compactMap { headings.firstIndex(of: $0) }.first }
        let shelf = index(columns.shelf), title = index(columns.title), authors = index(columns.authors)
        let moreAuthors = index(columns.moreAuthors), form = index(columns.form), pages = index(columns.pages)
        let rating = index(columns.rating), readCount = index(columns.readCount)
        let datesRead = index(columns.datesRead), lastRead = index(columns.lastRead)
        // Every heading of the ISBN list is tried in turn, on each row.
        let isbns = columns.isbn.compactMap { headings.firstIndex(of: $0) }

        var items: [ReadingHistoryItem] = [], unreadable: [Int] = []
        for (offset, row) in rows.enumerated() {
            func cell(_ index: Int?) -> String? {
                guard let index, index < row.count else { return nil }
                let text = row[index].trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            guard var name = cell(title), let shelfName = cell(shelf) else {
                unreadable.append(offset + 1)
                continue
            }
            let kind = columns.shelves[shelfName.lowercased()] ?? .unknown
            var inSeries: String?, itsNumber: String?
            if let parted = HeldListFile.seriesInTitle(name) { (name, inSeries, itsNumber) = parted }
            var people = HeldListFile.names(cell(authors))
            for more in HeldListFile.names(cell(moreAuthors))
            where !people.contains(where: { $0.caseInsensitiveCompare(more) == .orderedSame }) {
                people.append(more)
            }
            var days: [Date] = []
            if kind == .read {
                days = cell(datesRead).map(daysRead) ?? []
                if days.isEmpty, let last = cell(lastRead).flatMap({ dates(in: $0).last }) { days = [last] }
            }
            items.append(ReadingHistoryItem(
                title: name, authors: people, isbn: isbns.lazy.compactMap { cell($0).flatMap(HeldListFile.isbn) }.first,
                series: inSeries, seriesNumber: itsNumber, form: cell(form).flatMap(HeldListFile.form),
                pageCount: cell(pages).flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }, shelf: kind,
                readOn: days.sorted(),
                timesRead: max(cell(readCount).flatMap { Int($0) } ?? 0, kind == .read ? 1 : 0),
                rating: cell(rating).map(stars) ?? 0))
        }
        return (source, items, unreadable)
    }

    /// A star rating as the nearest whole star, halves up: "3.5" is 4, "3.25" is 3.
    /// Anything unreadable, or outside 0 to 5, is none.
    static func stars(_ text: String) -> Int {
        guard let value = Double(text), (0...5).contains(value) else { return 0 }
        return Int((value + 0.5).rounded(.down))
    }

    /// The days of a "Dates Read" cell: parted by commas, each one a day or a range
    /// of days, where the end of a range is the day it was finished.
    static func daysRead(_ text: String) -> [Date] {
        text.components(separatedBy: ",").compactMap { dates(in: $0).last }
    }

    /// Every day written in the text as 2026/01/12 or 2026-01-12, in the order written.
    private static func dates(in text: String) -> [Date] {
        guard let regex = try? NSRegularExpression(pattern: #"(\d{4})[/-](\d{2})[/-](\d{2})"#) else { return [] }
        let calendar = Calendar.current
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            let parts = (1...3).compactMap { Range(match.range(at: $0), in: text).flatMap { Int(text[$0]) } }
            guard parts.count == 3 else { return nil }
            // At noon, so that no change of time zone moves it to another day.
            let components = DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)
            guard let date = calendar.date(from: components),
                  calendar.dateComponents([.year, .month, .day], from: date) == DateComponents(year: parts[0], month: parts[1], day: parts[2])
            else { return nil }
            return date
        }
    }
}

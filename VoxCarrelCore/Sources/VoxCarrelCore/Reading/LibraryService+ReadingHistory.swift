import Foundation

/// What bringing in a reading history does, or would do, row by row.
public struct ReadingHistoryReport: Equatable, Sendable {
    /// One book of the report, with a word on what happens to it.
    public struct Line: Equatable, Sendable {
        public var title: String
        public var authors: [String]
        public var note: String

        public init(title: String, authors: [String], note: String) {
            self.title = title
            self.authors = authors
            self.note = note
        }
    }

    /// Books the library has that gain a reading, a rating, a page count or a status.
    public var matched: [Line] = []
    /// Books that come in as read (or being read), not owned.
    public var newRead: [Line] = []
    /// Books that come in on the wish list.
    public var newWished: [Line] = []
    /// Rows that change nothing: what they say is already there.
    public var nothingNew = 0
    /// Rows left alone because they fit more than one book, or fit one only loosely.
    public var notMatched: [Line] = []
    /// Rows not finished, or that could not be read: the note says which.
    public var skipped: [Line] = []

    public init() {}

    /// True when bringing the file in would change no book.
    public var changesNothing: Bool { matched.isEmpty && newRead.isEmpty && newWished.isEmpty }
}

extension LibraryService {
    /// Brings in the reading history of a Goodreads or StoryGraph export: readings, ratings,
    /// page counts and what is being read go to the books the library has, and books it does
    /// not have come in without files, as read but not owned or as wished for.
    ///
    /// Only what is empty is filled. A rating already set is kept; a page count already
    /// known is kept; a reading is added only when the book has none on that day, and one
    /// of unknown date only when the book has no reading at all. So the same file can be
    /// brought in again and changes nothing the second time.
    ///
    /// A row is matched as the list import matches (`existingMatches(for:)`), and left out
    /// when its title and author fit more than one book with no ISBN to settle it, or fit
    /// a book only loosely. Rows for one book are taken together.
    ///
    /// With `apply` false nothing is written: the report says what would happen. With
    /// `apply` true everything is one operation, which Undo takes back whole, with the
    /// books' read status, dates and ratings as they were.
    ///
    /// - Parameter unreadable: The numbers of rows the export reader could not read, to be
    ///   listed among those left out.
    @discardableResult
    public func bringInReadingHistory(
        _ items: [ReadingHistoryItem], from source: ReadingHistoryFile.Source,
        unreadable: [Int] = [], apply: Bool, now: Date = Date()
    ) throws -> ReadingHistoryReport {
        if apply { try refuseWhileLayoutChangeIsInterrupted() }
        var report = ReadingHistoryReport()
        var plans: [HistoryPlan] = []
        var planOfBook: [Int64: Int] = [:]
        var planOfNewBook: [String: Int] = [:]
        let books = try store.books(needsAttention: false)

        for item in items {
            let line = ReadingHistoryReport.Line(title: item.title, authors: item.authors, note: "")
            if item.shelf == .didNotFinish {
                report.skipped.append(with(line) { $0.note = "Did not finish" })
                continue
            }
            var metadata = BookMetadata(title: item.title, authors: item.authors)
            metadata.isbn = item.isbn
            metadata.series = item.series
            metadata.seriesNumber = item.seriesNumber
            metadata.pageCount = item.pageCount

            let index: Int
            // A row that brings a book in is never one that changes nothing.
            var bringsItIn = false
            switch try historyMatch(for: metadata, among: books) {
            case .unsure(let note):
                report.notMatched.append(with(line) { $0.note = note })
                continue
            case .book(let book):
                guard let id = book.id else { continue }
                if let known = planOfBook[id] {
                    index = known
                } else {
                    plans.append(HistoryPlan(existing: book, readings: try store.readings(forBook: id)))
                    index = plans.count - 1
                    planOfBook[id] = index
                }
            case .none:
                let key = Self.newBookKey(metadata)
                if let known = planOfNewBook[key] {
                    index = known
                } else {
                    var book = Book(metadata: metadata, folderPath: nil, needsAttention: false, dateAdded: now)
                    let holding: Holding = item.shelf == .wanted ? .wished : .readNotOwned
                    book.externalCopies = [
                        ExternalCopy(kind: .other, form: item.form ?? .ebook, placeName: source.rawValue, holding: holding)
                    ]
                    plans.append(HistoryPlan(new: book, line: line))
                    index = plans.count - 1
                    planOfNewBook[key] = index
                    bringsItIn = true
                }
            }
            if !plans[index].take(item, list: source.rawValue), !bringsItIn { report.nothingNew += 1 }
        }
        for row in unreadable {
            report.skipped.append(.init(title: "Row \(row)", authors: [], note: "Could not be read"))
        }

        for plan in plans {
            switch (plan.before, plan.book.notOwned) {
            case (nil, .wished?):
                report.newWished.append(plan.line)
            case (nil, _):
                report.newRead.append(with(plan.line) { $0.note = plan.note })
            case (_?, _) where plan.changed:
                report.matched.append(with(plan.line) { $0.note = plan.note })
            default:
                break
            }
        }
        guard apply, !report.changesNothing else { return report }

        var operation = PendingOperation()
        operation.restoresReading = true
        for plan in plans where plan.before == nil || plan.changed {
            var files: [BookFile] = []
            var storedCover: String?
            if let id = plan.book.id {
                files = try store.files(bookId: id)
                storedCover = try saveStoredCoverForUndo(bookId: id, token: operation.token)
            }
            var write = LibraryChange.BookWrite(book: plan.book, files: files)
            // No file changes: the rows are written back as the rows they were.
            write.restoresFileIds = true
            // A started line is written as `apply` writes it, only when there is a date for it.
            write.readings = plan.readings.isEmpty && plan.startedOn != nil ? nil : plan.readings
            operation.add(
                write,
                snapshot: BookSnapshot(
                    bookId: plan.book.id ?? 0, bookBefore: plan.before, filesBefore: files, fileStates: [],
                    storedCoverBefore: storedCover),
                storedCover: .keep, records: [])
        }
        _ = try commit(operation, label: "Bring in reading history")
        return report
    }

    private enum HistoryMatch {
        case book(Book)
        case none
        case unsure(String)
    }

    /// The book a row is, by `existingMatches(for:)`; unsure when its title and first author
    /// fit more than one book, or fit one only up to a subtitle.
    private func historyMatch(for metadata: BookMetadata, among books: [Book]) throws -> HistoryMatch {
        guard let match = try existingMatches(for: metadata) else { return .none }
        switch match.strength {
        case .audibleID, .isbn:
            return .book(match.book)
        case .sure:
            let title = TitleMatch.parts(metadata.title)
            let author = KnownNames.authorKey(metadata.authors.first ?? "")
            let fitting = books.filter {
                KnownNames.authorKey($0.authors.first ?? "") == author
                    && TitleMatch.relation(title, TitleMatch.parts($0.title)) == .same
            }
            return fitting.count > 1 ? .unsure("Fits more than one book") : .book(match.book)
        case .possible:
            return .unsure("Close to a book you have, but not surely the same")
        }
    }

    /// What tells two rows for a book the library does not have yet as the same book.
    private static func newBookKey(_ metadata: BookMetadata) -> String {
        KnownNames.authorKey(metadata.authors.first ?? "") + "\u{1F}" + TitleMatch.parts(metadata.title).core
    }
}

/// What one book is to gain from the rows that are about it.
private struct HistoryPlan {
    /// The book as it will be.
    var book: Book
    /// The book as it is, or nil for one that comes in.
    let before: Book?
    var line: ReadingHistoryReport.Line
    /// The days of its readings, those it has and those to be added; nil for an unknown day.
    var days: [Date?]
    var readings: [PlannedReading] = []
    /// The day it was started, when a row gave it and that made it a book being read.
    var startedOn: Date?
    var gainedRating = false
    var gainedPages = false
    var startedReading = false

    init(existing book: Book, readings: [Reading]) {
        self.book = book
        before = book
        line = .init(title: book.title, authors: book.authors, note: "")
        days = readings.map(\.finished)
    }

    init(new book: Book, line: ReadingHistoryReport.Line) {
        self.book = book
        before = nil
        self.line = line
        days = []
    }

    var changed: Bool { !readings.isEmpty || gainedRating || gainedPages || startedReading || book != before }

    /// What happens to it, in a few words.
    var note: String {
        var parts: [String] = []
        if !readings.isEmpty { parts.append(readings.count == 1 ? "a reading" : "\(readings.count) readings") }
        if startedReading { parts.append("being read") }
        if gainedRating { parts.append("a rating") }
        if gainedPages { parts.append("a page count") }
        if before == nil {
            if readings.isEmpty { return startedReading ? "Being read" : "" }
            return readings.count == 1 ? "Read once" : "Read \(readings.count) times"
        }
        guard let last = parts.popLast() else { return "" }
        return "Adds " + (parts.isEmpty ? last : parts.joined(separator: ", ") + " and " + last)
    }

    /// Takes what a row says into the plan, filling only what is empty. False when the
    /// row adds nothing.
    mutating func take(_ item: ReadingHistoryItem, list: String) -> Bool {
        let was = (readings.count, book)
        switch item.shelf {
        case .read:
            let calendar = Calendar.current
            let hadReadings = !days.isEmpty
            for day in item.readOn
            where !days.contains(where: { $0.map { calendar.isDate($0, inSameDayAs: day) } ?? false }) {
                readings.append(PlannedReading(finished: day, basis: .source, list: list))
                days.append(day)
            }
            if !hadReadings {
                let unknown = max(item.timesRead, 1) - item.readOn.count
                for _ in 0..<max(unknown, 0) {
                    readings.append(PlannedReading(finished: nil, basis: .source, list: list))
                    days.append(nil)
                }
            }
            if readings.count > was.0 { finish() }
        case .reading:
            if book.readStatus == .unread {
                book.readStatus = .inProgress
                startedReading = true
                if book.dateStarted == nil, let started = item.started {
                    book.dateStarted = started
                    startedOn = started
                }
            } else if book.readStatus == .inProgress, book.dateStarted == nil, let started = item.started {
                book.dateStarted = started
            }
            if book.notOwned == .wished { readNotWished() }
        case .wanted, .didNotFinish:
            return false
        }
        if book.rating == 0, item.rating > 0 {
            book.rating = item.rating
            gainedRating = before != nil
        }
        if book.pageCount == nil, let pages = item.pageCount {
            book.pageCount = pages
            gainedPages = before != nil
        }
        return readings.count > was.0 || book != was.1
    }

    /// Makes an unread book finished; its date is the latest known reading.
    private mutating func finish() {
        // Where the reader is with a book being read again is theirs: it stays.
        if book.readStatus != .inProgress { book.readStatus = .finished }
        book.dateFinished = ([book.dateFinished] + days).compactMap { $0 }.max()
        startedReading = false
        if book.notOwned == .wished { readNotWished() }
    }

    /// A book wished for that has been read is read, not owned: its copies say so.
    private mutating func readNotWished() {
        book.externalCopies = book.externalCopies.map { copy in
            guard copy.holding == .wished else { return copy }
            return ExternalCopy(
                kind: copy.kind, form: copy.form, store: copy.store, placeName: copy.placeName,
                holding: .readNotOwned, since: copy.since, until: copy.until, asOf: copy.asOf)
        }
    }
}

/// A copy of a value with one change made to it.
private func with<T>(_ value: T, _ change: (inout T) -> Void) -> T {
    var value = value
    change(&value)
    return value
}

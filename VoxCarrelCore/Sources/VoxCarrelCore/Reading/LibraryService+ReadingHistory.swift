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
    /// Rows that change nothing: what they say is already there.
    public var nothingNew = 0
    /// Books the rows are about that the library does not have, one line a book: they are
    /// left as they are, and nothing is made of them.
    public var notInLibrary: [Line] = []
    /// Rows left alone because they fit more than one book, or fit one only loosely.
    public var notMatched: [Line] = []
    /// Rows not finished, or that could not be read: the note says which.
    public var skipped: [Line] = []

    public init() {}

    /// True when bringing the file in would change no book.
    public var changesNothing: Bool { matched.isEmpty }
}

extension LibraryService {
    /// Brings in the reading history of a Goodreads or StoryGraph export: readings, ratings,
    /// page counts and what is being read go to the books the library has. A row about a
    /// book the library does not have changes nothing: it is listed in the report, and left
    /// as it is. So is a row on the want-to-read shelf.
    ///
    /// Only what is empty is filled. A rating already set is kept; a page count already
    /// known is kept; a reading is added only when the book has none on that day, and one
    /// of unknown date only when the book has no reading at all. So the same file can be
    /// brought in again and changes nothing the second time.
    ///
    /// A dated reading of the export takes the place of a reading the book has whose date
    /// is not known, or that is on a crowded day (`CrowdedDays.find`, over the person's
    /// readings before the import), one for one: that day was most likely not the day it
    /// was read. Undo puts back the date and the basis it had. Any other reading on another
    /// day stays, and the export's is added beside it: the review says so.
    ///
    /// A row is matched as the list import matches (`existingMatches(for:)`), and left out
    /// when its title and author fit more than one book with no ISBN to settle it, or fit
    /// a book only loosely. Rows for one book are taken together.
    ///
    /// With `apply` false nothing is written: the report says what would happen. With
    /// `apply` true everything is one operation, which Undo takes back whole, with the
    /// books' read status, dates and ratings as they were.
    ///
    /// Brought in for someone other than the owner (`patronId`), it adds their readings and
    /// nothing more: the book keeps its status, dates, rating and page count, and a row of
    /// what they are reading is left out. Only that person's readings are looked at, for the
    /// days already there and for those that may take the export's date; with no `patronId`,
    /// only the owner's. The owner's own id is the owner; a removed or unknown person is
    /// refused (`LibraryStore.checkedPatronId(_:)`).
    ///
    /// - Parameter unreadable: The numbers of rows the export reader could not read, to be
    ///   listed among those left out.
    @discardableResult
    public func bringInReadingHistory(
        _ items: [ReadingHistoryItem], from source: ReadingHistoryFile.Source,
        unreadable: [Int] = [], apply: Bool, for patronId: Int64? = nil
    ) throws -> ReadingHistoryReport {
        if apply { try refuseWhileLayoutChangeIsInterrupted() }
        let patronId = try store.checkedPatronId(patronId)
        var report = ReadingHistoryReport()
        var plans: [HistoryPlan] = []
        var planOfBook: [Int64: Int] = [:]
        var notInLibrary: Set<String> = []
        // The library is read once, and every row is matched against that reading.
        let index = LibraryMatchIndex(books: try store.books(needsAttention: false))
        let readings = try store.allReadings().filter { $0.patronId == patronId }
        let readingsOfBook = Dictionary(grouping: readings, by: \.bookId)
        let crowded = Set(CrowdedDays.find(in: readings).flatMap(\.readingIds))
        let inUpNext = Set(try store.upNextIds())

        for item in items {
            let line = ReadingHistoryReport.Line(title: item.title, authors: item.authors, note: "")
            // Whether a book was given up on is the owner's.
            if item.shelf == .didNotFinish, patronId != nil {
                report.skipped.append(with(line) { $0.note = "Did not finish: left out when bringing in for someone else" })
                continue
            }
            if item.shelf == .unknown {
                report.skipped.append(with(line) { $0.note = "On a shelf VoxCarrel does not know" })
                continue
            }
            if item.shelf == .reading, patronId != nil {
                report.skipped.append(with(line) { $0.note = "Being read: left out when bringing in for someone else" })
                continue
            }
            // Up Next is the owner's list.
            if item.shelf == .wanted, patronId != nil {
                report.skipped.append(with(line) { $0.note = "Want to read: left out when bringing in for someone else" })
                continue
            }
            var metadata = BookMetadata(title: item.title, authors: item.authors)
            metadata.isbn = item.isbn

            let planIndex: Int
            switch historyMatch(for: metadata, in: index) {
            case .unsure(let note):
                report.notMatched.append(with(line) { $0.note = note })
                continue
            case .book(let book):
                guard let id = book.id else { continue }
                if let known = planOfBook[id] {
                    planIndex = known
                } else {
                    let own = readingsOfBook[id] ?? []
                    plans.append(HistoryPlan(
                        existing: book, readings: own,
                        replaceable: own.filter { $0.finished == nil || crowded.contains($0.id) }.map(\.id),
                        inUpNext: inUpNext.contains(id), for: patronId))
                    planIndex = plans.count - 1
                    planOfBook[id] = planIndex
                }
            case .none:
                // Rows for one book the library does not have are listed once.
                if notInLibrary.insert(Self.notInLibraryKey(metadata)).inserted { report.notInLibrary.append(line) }
                continue
            }
            if !plans[planIndex].take(item, list: source.rawValue) { report.nothingNew += 1 }
        }
        for row in unreadable {
            report.skipped.append(.init(title: "Row \(row)", authors: [], note: "Could not be read"))
        }

        for plan in plans where plan.changed {
            report.matched.append(with(plan.line) { $0.note = plan.note })
        }
        guard apply, !report.changesNothing else { return report }

        var operation = PendingOperation()
        // The status and dates are the owner's: an import for someone else never set them.
        operation.restoresReading = patronId == nil
        // In the order of the export.
        operation.upNextAdded = plans.filter(\.queued).compactMap(\.book.id)
        operation.upNextRemoved = plans.filter(\.leavesUpNext).compactMap(\.book.id)
        for plan in plans where plan.changesBook {
            guard let id = plan.book.id else { continue }
            let files = try store.files(bookId: id)
            let storedCover = try saveStoredCoverForUndo(bookId: id, token: operation.token)
            var write = LibraryChange.BookWrite(book: plan.book, files: files)
            // No file changes: the rows are written back as the rows they were.
            write.restoresFileIds = true
            // A started line is written as `apply` writes it, only when there is a date for it.
            write.readings = plan.readings.isEmpty && plan.startedOn != nil ? nil : plan.readings
            if plan.stopped { write.stopLine = .init(at: plan.stoppedOn, list: source.rawValue) }
            for reading in plan.readings {
                guard let id = reading.replacing, let line = try store.finishedLine(id) else { continue }
                operation.readingLinesBefore.append(ReadingLineBefore(line))
            }
            operation.add(
                write,
                snapshot: BookSnapshot(
                    bookId: id, bookBefore: plan.before, filesBefore: files, fileStates: [],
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
    private func historyMatch(for metadata: BookMetadata, in index: LibraryMatchIndex) -> HistoryMatch {
        guard let match = index.match(for: metadata) else { return .none }
        switch match.strength {
        case .audibleID, .isbn:
            return .book(match.book)
        case .sure:
            let fitting = index.sameAuthorAndTitle(as: metadata)
            return fitting.count > 1 ? .unsure("Fits more than one book") : .book(match.book)
        case .possible:
            return .unsure("Close to a book you have, but not surely the same")
        }
    }

    /// What tells two rows for a book the library does not have as the same book.
    private static func notInLibraryKey(_ metadata: BookMetadata) -> String {
        KnownNames.authorKey(metadata.authors.first ?? "") + "\u{1F}" + TitleMatch.parts(metadata.title).core
    }
}

/// What one book is to gain from the rows that are about it.
private struct HistoryPlan {
    /// One reading of the book, one it has or one to be added.
    struct Day {
        /// The id of a reading the book has; nil for one to be added.
        var readingId: Int64?
        /// The day it was finished; nil when not known.
        var day: Date?
    }

    /// The book as it will be.
    var book: Book
    /// The book as it is.
    let before: Book
    var line: ReadingHistoryReport.Line
    /// Its readings, those it has (with any new date) and those to be added.
    var days: [Day]
    /// The readings it has whose day may be taken by the export's: of unknown date, or on
    /// a crowded day. In the order the book has them.
    var replaceable: [Int64]
    var readings: [PlannedReading] = []
    /// The day it was started, when a row gave it and that made it a book being read.
    var startedOn: Date?
    var gainedRating = false
    var gainedPages = false
    var startedReading = false
    /// The person the readings are for; nil for the owner. For anyone else the book itself
    /// is left as it is.
    let patronId: Int64?
    /// Whether the book is in Up Next already.
    let inUpNext: Bool
    /// Whether a row has it on the want-to-read shelf.
    private var wanted = false
    /// Whether a row made it a book given up on, and the day it says, if any.
    private(set) var stopped = false
    private(set) var stoppedOn: Date?

    init(existing book: Book, readings: [Reading], replaceable: [Int64], inUpNext: Bool, for patronId: Int64?) {
        self.book = book
        before = book
        line = .init(title: book.title, authors: book.authors, note: "")
        days = readings.map { Day(readingId: $0.id, day: $0.finished) }
        self.replaceable = replaceable
        self.patronId = patronId
        self.inUpNext = inUpNext
    }

    /// Whether the book is to be put in Up Next: it is wanted, not there yet, and has not
    /// been begun, by the rows or before.
    var queued: Bool { wanted && !inUpNext && book.readStatus == .unread }

    /// Whether the book leaves Up Next: it was given up on and is there.
    var leavesUpNext: Bool { stopped && inUpNext }

    var changesBook: Bool { !readings.isEmpty || gainedRating || gainedPages || startedReading || book != before }
    var changed: Bool { changesBook || queued }

    /// The readings added, not counting those that give a reading the book has its date.
    private var added: Int { readings.filter { $0.replacing == nil }.count }
    private var redated: Int { readings.count - added }
    /// Whether the book keeps a reading of its own that the import leaves as it is.
    private var keepsOne: Bool {
        days.contains { day in day.readingId.map { id in !readings.contains { $0.replacing == id } } ?? false }
    }

    /// What happens to it, in a few words.
    var note: String {
        var parts: [String] = []
        if added > 0 {
            if keepsOne {
                parts.append(added == 1 ? "a second reading" : "\(added) more readings")
            } else {
                parts.append(added == 1 ? "a reading" : "\(added) readings")
            }
        }
        if redated > 0 { parts.append(redated == 1 ? "the date of a reading" : "the dates of \(redated) readings") }
        if startedReading { parts.append("being read") }
        if gainedRating { parts.append("a rating") }
        if gainedPages { parts.append("a page count") }
        if queued { parts.append("to Up Next") }
        guard let last = parts.popLast() else { return stopped ? "Did not finish" : "" }
        let adds = "Adds " + (parts.isEmpty ? last : parts.joined(separator: ", ") + " and " + last)
        return stopped ? "Did not finish; " + adds.prefix(1).lowercased() + adds.dropFirst() : adds
    }

    /// Takes what a row says into the plan, filling only what is empty. False when the
    /// row adds nothing.
    mutating func take(_ item: ReadingHistoryItem, list: String) -> Bool {
        let was = (readings.count, book)
        switch item.shelf {
        case .read:
            let calendar = Calendar.current
            let hadReadings = !days.isEmpty
            for day in item.readOn {
                if let same = days.firstIndex(where: { $0.day.map { calendar.isDate($0, inSameDayAs: day) } ?? false }) {
                    // A reading on that day is there already, and that is its day.
                    if let id = days[same].readingId { replaceable.removeAll { $0 == id } }
                    continue
                }
                if !replaceable.isEmpty {
                    let id = replaceable.removeFirst()
                    readings.append(PlannedReading(finished: day, basis: .source, list: list, replacing: id, patronId: patronId))
                    if let at = days.firstIndex(where: { $0.readingId == id }) { days[at].day = day }
                } else {
                    readings.append(PlannedReading(finished: day, basis: .source, list: list, patronId: patronId))
                    days.append(Day(readingId: nil, day: day))
                }
            }
            if !hadReadings {
                let unknown = max(item.timesRead, 1) - item.readOn.count
                for _ in 0..<max(unknown, 0) {
                    readings.append(PlannedReading(finished: nil, basis: .source, list: list, patronId: patronId))
                    days.append(Day(readingId: nil, day: nil))
                }
            }
            if readings.count > was.0, patronId == nil { finish() }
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
        case .wanted:
            // Up Next is the owner's; only a book not yet begun goes in.
            guard patronId == nil, !inUpNext, !wanted, book.readStatus == .unread else { return false }
            wanted = true
            return true
        case .didNotFinish:
            // Only a book not finished is given up on, and only by its owner.
            guard patronId == nil, book.readStatus == .unread || book.readStatus == .inProgress else { return false }
            book.readStatus = .didNotFinish
            stopped = true
            stoppedOn = item.readOn.last ?? item.started
            startedReading = false
        case .unknown:
            return false
        }
        // The rating and the page count are the owner's.
        guard patronId == nil else { return readings.count > was.0 }
        if book.rating == 0, item.rating > 0 {
            book.rating = item.rating
            gainedRating = true
        }
        if book.pageCount == nil, let pages = item.pageCount {
            book.pageCount = pages
            gainedPages = true
        }
        return readings.count > was.0 || book != was.1
    }

    /// Makes an unread book finished; its date is the latest known reading.
    private mutating func finish() {
        // Where the reader is with a book being read again is theirs: it stays.
        if book.readStatus != .inProgress { book.readStatus = .finished }
        let known = days.compactMap(\.day)
        // A day another took the place of is not the book's any more.
        book.dateFinished = redated > 0 ? known.max() ?? book.dateFinished : ([book.dateFinished] + known).compactMap { $0 }.max()
        startedReading = false
    }
}

/// A copy of a value with one change made to it.
private func with<T>(_ value: T, _ change: (inout T) -> Void) -> T {
    var value = value
    change(&value)
    return value
}

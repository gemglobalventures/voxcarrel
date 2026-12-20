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
        var notInLibrary: Set<String> = []
        // The library is read once, and every row is matched against that reading.
        let index = LibraryMatchIndex(books: try store.books(needsAttention: false))
        var planner = HistoryPlanner(
            readings: try store.allReadings().filter { $0.patronId == patronId }, upNext: Set(try store.upNextIds()),
            patronId: patronId)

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
                planIndex = planner.plan(for: book, id: id)
            case .none:
                // Rows for one book the library does not have are listed once.
                if notInLibrary.insert(Self.notInLibraryKey(metadata)).inserted { report.notInLibrary.append(line) }
                continue
            }
            if !planner.plans[planIndex].take(item, list: source.rawValue) { report.nothingNew += 1 }
        }
        for row in unreadable {
            report.skipped.append(.init(title: "Row \(row)", authors: [], note: "Could not be read"))
        }

        for plan in planner.plans where plan.changed {
            report.matched.append(with(plan.line) { $0.note = plan.note })
        }
        guard apply, !report.changesNothing else { return report }

        var operation = try historyOperation(planner.plans, from: source.rawValue)
        // The status and dates are the owner's: an import for someone else never set them.
        operation.restoresReading = patronId == nil
        _ = try commit(operation, label: "Bring in reading history")
        return report
    }

    /// The one operation that carries out the plans, of a history or of Readwise Books
    /// (`source`, which each line written names).
    func historyOperation(_ plans: [HistoryPlan], from source: String) throws -> PendingOperation {
        var operation = PendingOperation()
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
            if plan.stopped { write.stopLine = .init(at: plan.stoppedOn, list: source) }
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
        return operation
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

/// The plans of an import, one for each book its rows are about, made as rows come.
struct HistoryPlanner {
    private(set) var readingsOfBook: [Int64: [Reading]]
    private let crowded: Set<Int64>
    private let upNext: Set<Int64>
    private let patronId: Int64?
    private let withinDays: Int
    private var planOfBook: [Int64: Int] = [:]
    /// In the order their first rows came.
    var plans: [HistoryPlan] = []

    /// - Parameters:
    ///   - readings: Those of the person the import is for.
    ///   - withinDays: How far from a reading here a finish may be and still be that reading.
    init(readings: [Reading], upNext: Set<Int64>, patronId: Int64?, withinDays: Int = 0) {
        readingsOfBook = Dictionary(grouping: readings, by: \.bookId)
        crowded = Set(CrowdedDays.find(in: readings).flatMap(\.readingIds))
        self.upNext = upNext
        self.patronId = patronId
        self.withinDays = withinDays
    }

    /// Where in `plans` the plan of a book is, made when it has none.
    mutating func plan(for book: Book, id: Int64) -> Int {
        if let known = planOfBook[id] { return known }
        let own = readingsOfBook[id] ?? []
        plans.append(HistoryPlan(
            existing: book, readings: own, replaceable: own.filter { $0.finished == nil || crowded.contains($0.id) }.map(\.id),
            inUpNext: upNext.contains(id), for: patronId, withinDays: withinDays))
        planOfBook[id] = plans.count - 1
        return plans.count - 1
    }
}

/// What one book is to gain from the rows that are about it.
struct HistoryPlan {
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
    /// How far from a reading here a finish may be and still be that reading; 0 for the
    /// same day. With more, the note says the days, since they decide it.
    private let withinDays: Int
    /// A finish taken as a reading of another day: the day here, and the import's.
    private var keptAsOne: (here: Date, there: Date)?
    /// Sessions of Readwise Books that come, change and go with it.
    var sessionsAdded = 0
    var sessionsUpdated = 0
    var sessionsRemoved = 0
    /// Sessions that come from another book here, and that go as the owner left their book out.
    var sessionsMoved = 0
    var sessionsTakenOut = 0

    init(
        existing book: Book, readings: [Reading], replaceable: [Int64], inUpNext: Bool, for patronId: Int64?,
        withinDays: Int = 0
    ) {
        self.book = book
        before = book
        line = .init(title: book.title, authors: book.authors, note: "")
        days = readings.map { Day(readingId: $0.id, day: $0.finished) }
        self.replaceable = replaceable
        self.patronId = patronId
        self.inUpNext = inUpNext
        self.withinDays = withinDays
    }

    /// Whether the book is to be put in Up Next: it is wanted, not there yet, and has not
    /// been begun, by the rows or before.
    var queued: Bool { wanted && !inUpNext && book.readStatus == .unread }

    /// Whether the book leaves Up Next: it was given up on and is there.
    var leavesUpNext: Bool { stopped && inUpNext }

    var changesBook: Bool { !readings.isEmpty || gainedRating || gainedPages || startedReading || book != before }
    var changed: Bool { changesBook || queued || changesSessions }
    private var changesSessions: Bool { sessionsAdded + sessionsUpdated + sessionsRemoved + sessionsMoved + sessionsTakenOut > 0 }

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
            if withinDays > 0, added == 1, let day = readings.first(where: { $0.replacing == nil })?.finished {
                parts[parts.count - 1] += " finished \(ReadwiseBooksReport.dayText(day))"
            }
        }
        if redated > 0 { parts.append(redated == 1 ? "the date of a reading" : "the dates of \(redated) readings") }
        if startedReading { parts.append("being read") }
        if !startedReading, before.dateStarted == nil, book.dateStarted != nil { parts.append("the day it was started") }
        if gainedRating { parts.append("a rating") }
        if gainedPages { parts.append("a page count") }
        if sessionsAdded > 0 { parts.append(sessionsAdded == 1 ? "1 session" : "\(sessionsAdded) sessions") }
        if queued { parts.append("to Up Next") }
        var said: [String] = stopped ? ["did not finish"] : []
        if let last = parts.popLast() {
            said.append("adds " + (parts.isEmpty ? last : parts.joined(separator: ", ") + " and " + last))
        }
        var sessions: [String] = []
        if sessionsUpdated > 0 { sessions.append(sessionsUpdated == 1 ? "updates 1 session" : "updates \(sessionsUpdated) sessions") }
        if sessionsRemoved > 0 {
            let what = sessionsUpdated > 0 ? "" : sessionsRemoved == 1 ? " session" : " sessions"
            sessions.append("removes \(sessionsRemoved)\(what) deleted in Readwise")
        }
        if sessionsMoved > 0 { said.append(sessionsMoved == 1 ? "moves 1 session here" : "moves \(sessionsMoved) sessions here") }
        if sessionsTakenOut > 0 { said.append(sessionsTakenOut == 1 ? "takes out 1 session" : "takes out \(sessionsTakenOut) sessions") }
        if !sessions.isEmpty { said.append(sessions.joined(separator: " and ")) }
        let text = said.joined(separator: "; ")
        let note = text.prefix(1).uppercased() + text.dropFirst()
        guard let keptAsOne else { return note }
        let (here, there) = (ReadwiseBooksReport.dayText(keptAsOne.here), ReadwiseBooksReport.dayText(keptAsOne.there))
        return "\(note). Finished \(here) here, \(there) there: kept as one reading, with your date"
    }

    /// Leaves a reading brought in before as it is: no other row's date is given to it.
    mutating func keep(_ item: ReadingHistoryItem) {
        for day in item.readOn {
            guard let same = nearest(to: day, in: .current), let id = days[same].readingId else { continue }
            replaceable.removeAll { $0 == id }
        }
    }

    /// Takes what a row says into the plan, filling only what is empty. False when the
    /// row adds nothing.
    mutating func take(_ item: ReadingHistoryItem, list: String) -> Bool {
        let was = (readings.count, book)
        switch item.shelf {
        case .read:
            let calendar = Calendar.current
            let hadReadings = !days.isEmpty
            var isDated = false
            for day in item.readOn {
                if let same = nearest(to: day, in: calendar) {
                    // That reading is there already, and its day stays.
                    if let id = days[same].readingId {
                        replaceable.removeAll { $0 == id }
                        if let here = days[same].day, !calendar.isDate(here, inSameDayAs: day) { keptAsOne = (here, day) }
                    }
                    continue
                }
                // Another entry for the book there had no date: this is that finish.
                if withinDays > 0, let undated = readings.firstIndex(where: { $0.replacing == nil && $0.finished == nil }),
                   let at = days.firstIndex(where: { $0.readingId == nil && $0.day == nil })
                {
                    readings[undated].finished = day
                    days[at].day = day
                    isDated = true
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
            if readings.count > was.0 || isDated, patronId == nil { finish(hadReadings: before.dateFinished != nil || days.contains { $0.readingId != nil }) }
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

    /// Takes a rating alone, where the book has none.
    mutating func take(rating: Int) -> Bool {
        guard patronId == nil, book.rating == 0, rating > 0 else { return false }
        book.rating = rating
        gainedRating = true
        return true
    }

    /// The reading nearest to a day, among those no more than `withinDays` from it.
    private func nearest(to day: Date, in calendar: Calendar) -> Int? {
        days.indices.compactMap { index in days[index].day.map { (index, Self.daysApart($0, day, in: calendar)) } }
            .filter { $0.1 <= withinDays }.min { $0.1 < $1.1 }?.0
    }

    /// How many days lie between two, whatever the time of each. Rounded, since a day on
    /// which the clocks change is an hour longer or shorter.
    static func daysApart(_ a: Date, _ b: Date, in calendar: Calendar) -> Int {
        Int((abs(calendar.startOfDay(for: a).timeIntervalSince(calendar.startOfDay(for: b))) / 86_400).rounded())
    }

    /// Makes an unread book finished; its date is the latest known reading.
    private mutating func finish(hadReadings: Bool) {
        // Where the reader is with a book being read again is theirs: it stays. Readwise
        // Books is brought in again and again, so there a finish of what is being read,
        // no earlier than the day it was started, ends it.
        let ends = withinDays > 0 && {
            guard let started = book.dateStarted else { return !hadReadings }
            guard let finished = readings.compactMap(\.finished).max() else { return !hadReadings }
            return Calendar.current.startOfDay(for: finished) >= Calendar.current.startOfDay(for: started)
        }()
        if book.readStatus != .inProgress || ends { book.readStatus = .finished }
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

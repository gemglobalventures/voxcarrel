import Foundation

/// What bringing in Readwise Books does, or would do.
public struct ReadwiseBooksReport: Equatable, Sendable {
    public typealias Line = ReadingHistoryReport.Line

    /// A book there that could be more than one here, or that the owner said to leave out.
    public struct Choice: Equatable, Sendable, Identifiable {
        public var readwiseId: String
        public var title: String
        public var authors: [String]
        public var note: String
        public var candidates: [Candidate]
        public var id: String { readwiseId }
    }

    /// A book here that it could be.
    public struct Candidate: Equatable, Sendable, Identifiable {
        public var bookId: Int64
        public var title: String
        public var authors: [String]
        /// "Audiobook, 4 h 12 min", "EPUB": what tells two of one title apart.
        public var form: String
        public var id: Int64 { bookId }
    }

    /// Books the library has that gain something.
    public var matched: [Line] = []
    /// Books only the owner can place.
    public var toChoose: [Choice] = []
    /// Books whose reading is here already.
    public var nothingNew = 0
    public var notInLibrary: [Line] = []
    /// Books on a shelf that says nothing VoxCarrel can use.
    public var leftOut: [Line] = []
    /// Books the owner said to leave out, who may think again.
    public var answeredOut: [Choice] = []
    /// How many answers of the owner's would be kept.
    public var newAnswers = 0
    /// What was read: books not deleted there, and sessions not deleted.
    public var books = 0
    public var sessions = 0

    public init() {}

    /// True when bringing it in would change nothing, not even what is remembered.
    public var changesNothing: Bool { matched.isEmpty && newAnswers == 0 }

    /// "14 December", with the year when it is not this one, as the Mac writes it.
    public static func dayText(_ day: Date, now: Date = Date()) -> String {
        let thisYear = Calendar.current.isDate(day, equalTo: now, toGranularity: .year)
        let style = Date.FormatStyle.dateTime.day().month(.wide)
        return day.formatted(thisYear ? style : style.year())
    }
}

extension LibraryService {
    /// A finish there this many days or fewer from one here is the same reading: two
    /// apps seldom mark one book finished at the same moment.
    static let readwiseSameReadingDays = 3

    /// Brings in what was read in Readwise Books: finished dates, ratings and shelves go
    /// to the books the library has, by the rules of the reading history import, and each
    /// session beside them. Nothing the owner set is replaced.
    ///
    /// A finish no more than `readwiseSameReadingDays` from a reading already here is that
    /// reading, and the date here stays. A session is known by Readwise's id for it: the
    /// same one is never added twice, one changed there is changed here, and one deleted
    /// there goes. One still going on waits for the next time.
    ///
    /// A book is the one the owner said it is (`answers`, or an answer kept from before),
    /// the one it was brought in as before, or the one its edition, title and author
    /// fit; when they fit more than one it is listed for the owner to choose.
    ///
    /// Everything is the owner's reading. With `apply` false nothing is written. With
    /// `apply` true it is one operation, which Undo takes back whole, answers too.
    ///
    /// - Parameter answers: By Readwise's book id: the book here, or nil to leave it out.
    @discardableResult
    public func bringInReadwiseBooks(
        _ read: ReadwiseBooksRead, answers: [String: Int64?] = [:], apply: Bool
    ) throws -> ReadwiseBooksReport {
        if apply { try refuseWhileLayoutChangeIsInterrupted() }
        var report = ReadwiseBooksReport()
        // All of the library that is needed is read once, here.
        let library = try store.books(needsAttention: false)
        let index = LibraryMatchIndex(books: library)
        let bookOfId = Dictionary(library.compactMap { book in book.id.map { ($0, book) } }, uniquingKeysWith: { first, _ in first })
        var planner = HistoryPlanner(
            readings: try store.allReadings().filter { $0.patronId == nil }, upNext: Set(try store.upNextIds()), patronId: nil,
            withinDays: Self.readwiseSameReadingDays)
        let holder = try store.bookHolding()
        let keptSessions = Dictionary(
            try store.storedSessions(from: ReadingSession.readwise).map { ($0.sourceId, $0) }, uniquingKeysWith: { first, _ in first })
        let keptAnswers = Dictionary(try store.readwiseAnswers().map { ($0.readwiseId, $0.bookId) }, uniquingKeysWith: { first, _ in first })
        let sessionsOfBook = Dictionary(grouping: read.sessions, by: \.bookId)
        var writes = ReadwiseWrites()
        /// The books there that each plan is made of.
        var sourcesOfPlan: [Int: [String]] = [:]

        report.sessions = read.sessions.filter { !$0.isDeleted }.count
        for theirs in read.books where theirs.shelf != "deleted" {
            report.books += 1
            let line = ReadwiseBooksReport.Line(title: theirs.title, authors: theirs.authors, note: "")
            let sessions = sessionsOfBook[theirs.id] ?? []
            guard let item = Self.historyItem(theirs) else {
                report.leftOut.append(.init(title: line.title, authors: line.authors, note: Self.shelfNote(theirs.shelf)))
                continue
            }
            // Of a paused book only its sessions are of use.
            if theirs.shelf == "paused", sessions.isEmpty {
                report.nothingNew += 1
                continue
            }

            func choice(_ note: String, _ books: [Book]) throws -> ReadwiseBooksReport.Choice {
                .init(
                    readwiseId: theirs.id, title: theirs.title, authors: theirs.authors, note: note,
                    candidates: try books.compactMap { try candidate($0) })
            }
            // A book the owner named that has gone since is no answer.
            let given = answers[theirs.id].flatMap { answer in answer.map { bookOfId[$0] != nil } ?? true ? Optional(answer) : nil }
            let kept = keptAnswers[theirs.id].flatMap { answer in answer.map { bookOfId[$0] != nil } ?? true ? Optional(answer) : nil }
            if let given, given != kept {
                writes.answers.append(ReadwiseAnswer(readwiseId: theirs.id, bookId: given))
                report.newAnswers += 1
            }
            let book: Book
            if let answer = given ?? kept {
                guard let id = answer, let chosen = bookOfId[id] else {
                    report.answeredOut.append(try choice("You chose to leave it out", index.candidates(for: Self.metadata(theirs))))
                    continue
                }
                book = chosen
            } else {
                let fitting = index.candidates(for: Self.metadata(theirs))
                guard let first = fitting.first else {
                    report.notInLibrary.append(line)
                    continue
                }
                let isSure = fitting.count == 1 && index.match(for: Self.metadata(theirs)).map { $0.strength != .possible } ?? false
                guard isSure else {
                    let waiting = sessions.filter { !$0.isDeleted }.count
                    let loose = index.match(for: Self.metadata(theirs))?.strength == .possible
                    let note = (loose ? "Close to " : "Fits ") + (fitting.count == 1 ? "a book" : "\(Self.word(fitting.count)) books") + " you have"
                        + (waiting == 0 ? "" : waiting == 1 ? ". 1 session waiting" : ". \(waiting) sessions waiting")
                    report.toChoose.append(try choice(note, fitting))
                    continue
                }
                book = first
            }

            guard let id = book.id else { continue }
            let at = planner.plan(for: book, id: id)
            let wasNew = theirs.shelf == "paused" ? false : planner.plans[at].take(item, list: ReadingSession.readwise)
            let changes = Self.take(sessions, of: id, kept: keptSessions, holder: holder, into: &writes)
            planner.plans[at].sessionsAdded += changes.added
            planner.plans[at].sessionsUpdated += changes.updated
            planner.plans[at].sessionsRemoved += changes.removed
            if !wasNew, changes == (0, 0, 0) { report.nothingNew += 1 }
            if given == nil, kept == nil { sourcesOfPlan[at, default: []].append(theirs.id) }
        }

        for plan in planner.plans where plan.changed {
            report.matched.append(.init(title: plan.line.title, authors: plan.line.authors, note: plan.note))
        }
        guard apply, !report.changesNothing else { return report }

        // Which book each was brought in as is remembered, so that a new title or a merge
        // here does not make it another book the next time.
        for (at, sources) in sourcesOfPlan where planner.plans[at].changed {
            writes.answers += sources.map { ReadwiseAnswer(readwiseId: $0, bookId: planner.plans[at].book.id) }
        }
        let answered = Set(writes.answers.map(\.readwiseId))
        writes.answersBefore = try store.storedReadwiseAnswers().filter { answered.contains($0.readwiseId) }
        var operation = try historyOperation(planner.plans, from: ReadingSession.readwise)
        operation.restoresReading = true
        operation.readwise = writes
        _ = try commit(operation, label: "Bring in from Readwise Books")
        return report
    }

    /// Works out what a book's sessions there change of those kept here.
    private static func take(
        _ sessions: [ReadwiseBookSession], of bookId: Int64, kept: [String: ReadingSession], holder: (Int64) -> Int64,
        into writes: inout ReadwiseWrites
    ) -> (added: Int, updated: Int, removed: Int) {
        var counts = (added: 0, updated: 0, removed: 0)
        for theirs in sessions {
            let before = kept[theirs.id]
            if theirs.isDeleted {
                guard let before else { continue }
                writes.sessionsRemoved.append(theirs.id)
                writes.sessionsBefore.append(before)
                counts.removed += 1
                continue
            }
            guard let end = theirs.end else { continue }
            let session = ReadingSession(
                source: ReadingSession.readwise, sourceId: theirs.id, bookId: bookId, start: theirs.start, end: end,
                seconds: theirs.seconds, format: theirs.format)
            if let before {
                var held = before
                held.bookId = holder(before.bookId)
                guard !held.saysTheSame(as: session) else { continue }
                writes.sessionsBefore.append(before)
                counts.updated += 1
            } else {
                // Paused from start to end: no time was spent.
                guard session.seconds > 0 else { continue }
                counts.added += 1
            }
            writes.sessions.append(session)
        }
        return counts
    }

    /// A book there as a row of a reading history; nil for a shelf that says nothing of use.
    private static func historyItem(_ book: ReadwiseBook) -> ReadingHistoryItem? {
        let shelf: ReadingHistoryItem.Shelf
        var days: [Date] = []
        switch book.shelf {
        case "finished":
            shelf = .read
            days = [book.finished].compactMap { $0 }
        case "currently_reading": shelf = .reading
        case "did_not_finish":
            shelf = .didNotFinish
            days = [book.finished ?? book.shelved].compactMap { $0 }
        case "want_to_read": shelf = .wanted
        case "paused": shelf = .unknown
        default: return nil
        }
        // Quarters of a star become whole ones; a rating given is never none.
        let rating = book.rating.map { $0 > 0 ? min(5, max(1, Int($0.rounded(.toNearestOrAwayFromZero)))) : 0 } ?? 0
        return ReadingHistoryItem(
            title: book.title, authors: book.authors, isbn: book.isbn, shelf: shelf, readOn: days.map(day),
            started: book.started.map(day), rating: rating)
    }

    /// The day a moment falls on, at noon, as the exports' days are. Midnight exactly in
    /// London is a date given with no time, and is that date wherever the Mac is.
    private static func day(_ moment: Date) -> Date {
        let here = Calendar.current
        var from = here
        if moment.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400) == 0, let utc = TimeZone(secondsFromGMT: 0) {
            from = Calendar(identifier: here.identifier)
            from.timeZone = utc
        }
        var parts = from.dateComponents([.era, .year, .month, .day], from: moment)
        parts.hour = 12
        return here.date(from: parts) ?? moment
    }

    private static func shelfNote(_ shelf: String) -> String {
        switch shelf {
        case "interested": "On the Interested shelf in Readwise"
        case "unsorted": "Not on a shelf in Readwise yet"
        default: "On a shelf VoxCarrel does not know"
        }
    }

    private static func metadata(_ book: ReadwiseBook) -> BookMetadata {
        var metadata = BookMetadata(title: book.title, authors: book.authors)
        metadata.isbn = book.isbn
        metadata.asin = book.asin
        return metadata
    }

    private static func word(_ count: Int) -> String {
        let words = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
        return words.indices.contains(count) ? words[count] : String(count)
    }

    private func candidate(_ book: Book) throws -> ReadwiseBooksReport.Candidate? {
        guard let id = book.id else { return nil }
        let files = try store.files(bookId: id)
        let isAudio = files.contains { $0.role == .audio } || book.externalCopies.contains { $0.form == .audio }
        let ebooks = files.filter { $0.role == .ebook }.map { $0.format.rawValue.uppercased() }
        var forms: [String] = []
        if isAudio {
            let minutes = Int((book.durationSeconds ?? 0) / 60)
            let length = minutes == 0 ? "" : minutes >= 60 ? ", \(minutes / 60) h \(minutes % 60) min" : ", \(minutes) min"
            forms.append("Audiobook" + length)
        }
        if !ebooks.isEmpty {
            forms += Set(ebooks).sorted()
        } else if book.externalCopies.contains(where: { $0.form == .ebook }) {
            forms.append("Ebook")
        }
        return .init(bookId: id, title: book.title, authors: book.authors, form: forms.joined(separator: " and "))
    }
}

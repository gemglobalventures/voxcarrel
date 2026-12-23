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
        /// The book it is taken as now; nil while it waits for an answer or is left out.
        public var current: Int64?
        public var id: String { readwiseId }
    }

    /// A book here that gains something, with the books there it comes from: each can be
    /// said to be another book, or left out.
    public struct Matched: Equatable, Sendable {
        public var title: String
        public var authors: [String]
        public var note: String
        public var sources: [Choice]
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
    public var matched: [Matched] = []
    /// Books only the owner can place.
    public var toChoose: [Choice] = []
    /// Books whose reading is here already.
    public var nothingNew = 0
    /// Those of them that are taken as a book here, which the owner may change.
    public var settled: [Choice] = []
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
    /// How many entries, or days in them, could not be read.
    public var unread = 0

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
    /// fit; when they fit more than one it is listed for the owner to choose. Books that
    /// need attention count too: one whose file is missing is still the book that was read.
    ///
    /// An answer can be changed: its sessions go to the book now named, or are taken out
    /// when it is left out. A reading already added to the other book stays there.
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
        let library = try store.books()
        let files = Dictionary(grouping: try store.allFiles()) { $0.bookId ?? 0 }
        let index = LibraryMatchIndex(books: library)
        let bookOfId = Dictionary(library.compactMap { book in book.id.map { ($0, book) } }, uniquingKeysWith: { first, _ in first })
        var planner = HistoryPlanner(
            readings: try store.allReadings().filter { $0.patronId == nil }, upNext: Set(try store.upNextIds()), patronId: nil,
            withinDays: Self.readwiseSameReadingDays)
        let holder = try store.bookHolding()
        let keptSessions = Dictionary(
            try store.storedSessions(from: ReadingSession.readwise).map { ($0.sourceId, $0) }, uniquingKeysWith: { first, _ in first })
        let remembered = try store.readwiseAnswers()
        let keptAnswers = Dictionary(remembered.map { ($0.readwiseId, $0.bookId) }, uniquingKeysWith: { first, _ in first })
        let keptTaken = Dictionary(remembered.compactMap { kept in kept.taken.map { (kept.readwiseId, $0) } }, uniquingKeysWith: { first, _ in first })
        let sessionsOfBook = Dictionary(grouping: read.sessions, by: \.bookId)
        var writes = ReadwiseWrites()
        /// The books there that each plan is made of, and those of them to be remembered.
        var sourcesOfPlan: [Int: [ReadwiseBooksReport.Choice]] = [:]
        var rememberedOfPlan: [Int: [String]] = [:]
        /// What Readwise says now of each book that is taken as one here.
        var takenNow: [String: ReadwiseTaken] = [:]
        /// The books there that only the owner's other answers, or none, were about.
        var leftOutIds: Set<String> = []

        report.unread = read.unread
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

            func choice(_ note: String, _ books: [Book], current: Book? = nil) -> ReadwiseBooksReport.Choice {
                let all = books + (current.map { now in books.contains { $0.id == now.id } ? [] : [now] } ?? [])
                return .init(
                    readwiseId: theirs.id, title: theirs.title, authors: theirs.authors, note: note,
                    candidates: all.compactMap { Self.candidate($0, files: $0.id.flatMap { files[$0] } ?? []) }, current: current?.id)
            }
            // A book the owner named that has gone since is no answer.
            let given = answers[theirs.id].flatMap { answer in answer.map { bookOfId[$0] != nil } ?? true ? Optional(answer) : nil }
            let kept = keptAnswers[theirs.id].flatMap { answer in answer.map { bookOfId[$0] != nil } ?? true ? Optional(answer) : nil }
            if let given, given != kept {
                writes.answers.append(ReadwiseAnswer(readwiseId: theirs.id, bookId: given))
                report.newAnswers += 1
            }
            let book: Book
            let fitting = index.candidates(for: Self.metadata(theirs))
            if let answer = given ?? kept {
                guard let id = answer, let chosen = bookOfId[id] else {
                    report.answeredOut.append(choice("You chose to leave it out", fitting))
                    leftOutIds.insert(theirs.id)
                    continue
                }
                book = chosen
            } else {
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
                    report.toChoose.append(choice(note, fitting))
                    continue
                }
                book = first
            }

            guard let id = book.id else { continue }
            let at = planner.plan(for: book, id: id)
            let now = ReadwiseTaken(theirs)
            takenNow[theirs.id] = now
            let wasNew: Bool
            if theirs.shelf == "paused" {
                wasNew = false
            } else if let taken = keptTaken[theirs.id], kept == .some(id), taken.isSameReading(as: now) {
                // Brought in before, and Readwise says the same of it: what the owner has
                // changed since is theirs. Only a rating given there since is new.
                planner.plans[at].keep(item)
                wasNew = taken.rating != now.rating && planner.plans[at].take(rating: item.rating)
            } else {
                wasNew = planner.plans[at].take(item, list: ReadingSession.readwise)
            }
            let changes = Self.take(sessions, of: id, kept: keptSessions, holder: holder, into: &writes)
            planner.plans[at].sessionsAdded += changes.added
            planner.plans[at].sessionsUpdated += changes.updated
            planner.plans[at].sessionsMoved += changes.moved
            planner.plans[at].sessionsRemoved += changes.removed
            let source = choice("", fitting, current: book)
            if !wasNew, changes == (0, 0, 0, 0) {
                report.nothingNew += 1
                report.settled.append(source)
            } else {
                sourcesOfPlan[at, default: []].append(source)
            }
            if given == nil, kept == nil { rememberedOfPlan[at, default: []].append(theirs.id) }
        }

        // Sessions deleted there whose book has gone too, or is on a shelf of no use, and
        // those of a book the owner leaves out: they go from the book that has them here.
        let goneAlready = Set(writes.sessionsRemoved)
        for theirs in read.sessions where theirs.isDeleted || leftOutIds.contains(theirs.bookId) {
            guard !goneAlready.contains(theirs.id), let before = keptSessions[theirs.id],
                  let book = bookOfId[holder(before.bookId)], let id = book.id
            else { continue }
            writes.sessionsRemoved.append(theirs.id)
            writes.sessionsBefore.append(before)
            let at = planner.plan(for: book, id: id)
            if theirs.isDeleted { planner.plans[at].sessionsRemoved += 1 } else { planner.plans[at].sessionsTakenOut += 1 }
        }

        for (at, plan) in planner.plans.enumerated() where plan.changed {
            report.matched.append(.init(
                title: plan.line.title, authors: plan.line.authors, note: plan.note, sources: sourcesOfPlan[at] ?? []))
        }
        guard apply else { return report }

        // Which book each was brought in as is remembered, so that a new title or a merge
        // here does not make it another book the next time; also of a book that had it all.
        for (at, sources) in rememberedOfPlan {
            writes.answers += sources.map { ReadwiseAnswer(readwiseId: $0, bookId: planner.plans[at].book.id) }
        }
        // And so is what was brought in of each, with those remembered before.
        let stored = try store.storedReadwiseAnswers()
        let answering = Set(writes.answers.map(\.readwiseId))
        writes.answers += stored.filter { kept in
            !answering.contains(kept.readwiseId) && kept.bookId != nil && takenNow[kept.readwiseId].map { $0 != kept.taken } ?? false
        }
        for index in writes.answers.indices where writes.answers[index].bookId != nil {
            writes.answers[index].taken = takenNow[writes.answers[index].readwiseId]
        }
        // Nothing to bring in, as when a reading history already had it all: what was
        // matched is still kept, so that a reading taken away or a day put right here
        // later is not brought in again. Nothing changes that Undo would take back.
        if report.changesNothing {
            let fresh = writes.answers.filter { answer in !stored.contains(answer) }
            if !fresh.isEmpty { try store.keepReadwiseAnswers(fresh) }
            return report
        }
        let answered = Set(writes.answers.map(\.readwiseId))
        writes.answersBefore = stored.filter { answered.contains($0.readwiseId) }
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
    ) -> (added: Int, updated: Int, moved: Int, removed: Int) {
        var counts = (added: 0, updated: 0, moved: 0, removed: 0)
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
                if held.bookId == bookId { counts.updated += 1 } else { counts.moved += 1 }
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
        let rating = book.rating.map { $0 > 0 ? max(1, Int(min(5, $0).rounded(.toNearestOrAwayFromZero))) : 0 } ?? 0
        return ReadingHistoryItem(
            title: book.title, authors: book.authors, isbn: book.isbn, shelf: shelf, readOn: days.map { readwiseDay($0) },
            started: book.started.map { readwiseDay($0) }, rating: rating)
    }

    /// The day a moment falls on, at noon, as the exports' days are. Midnight exactly in
    /// London is a date given with no time, and is that date wherever the Mac is.
    static func readwiseDay(_ moment: Date, in here: Calendar = .current) -> Date {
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

    private static func candidate(_ book: Book, files: [BookFile]) -> ReadwiseBooksReport.Candidate? {
        guard let id = book.id else { return nil }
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

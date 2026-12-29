import Foundation
import GRDB

/// One time a book was finished, to be written by `LibraryStore.apply` as a line of its history.
public struct PlannedReading: Sendable {
    /// When it was finished; nil when the date is not known.
    public var finished: Date?
    public var basis: BookEvent.Basis
    /// Where the date came from ("Goodreads", "StoryGraph").
    public var list: String?
    /// The id of a finished line of the book that this reading takes the place of: that
    /// line is given this date, basis and list instead of a new line being written.
    public var replacing: Int64?
    /// The person who read it; nil for the owner. Written as the line's `patron` key, on a
    /// new line and on one it replaces.
    public var patronId: Int64?

    public init(
        finished: Date?, basis: BookEvent.Basis, list: String? = nil, replacing: Int64? = nil, patronId: Int64? = nil
    ) {
        self.finished = finished
        self.basis = basis
        self.list = list
        self.replacing = replacing
        self.patronId = patronId
    }
}

/// A finished line as it was before an operation gave it another date: what undo puts back.
struct ReadingLineBefore: Codable, Equatable, Sendable {
    var id: Int64
    var at: Date
    var basis: String
    var detail: [String: String]

    init(_ line: BookEvent) {
        id = line.id ?? 0
        at = line.at
        basis = line.basis.rawValue
        detail = line.detail
    }
}

/// Everything one operation changes in the database, applied in a single transaction.
public struct LibraryChange: Sendable {
    public struct BookWrite: Sendable {
        /// `book.id == nil` inserts; otherwise updates that book.
        public var book: Book
        /// The complete new file list for the book (replaces any existing rows).
        public var files: [BookFile]
        /// For undo: insert the file rows under the ids they carry instead of fresh ones,
        /// so that a restored book's files are the rows they were. The ids must be free.
        var restoresFileIds = false
        /// The book as the operation read it, when it began. Work on files takes long, and
        /// another Mac can have changed how far the book was read since: that is kept, unless
        /// the operation changes it too.
        var bookBefore: Book?
        /// When set, these replace the started and finished lines `apply` would write for
        /// this book: each is one finished line, written with the change's batch.
        public var readings: [PlannedReading]?
        /// When set, the did-not-finish line `apply` writes for this book takes this day
        /// (nil: of unknown date) and list, as a line from a source.
        public var stopLine: StopLine?

        public struct StopLine: Sendable, Equatable {
            public var at: Date?
            public var list: String?
            public init(at: Date?, list: String?) {
                self.at = at
                self.list = list
            }
        }

        public init(book: Book, files: [BookFile]) {
            self.book = book
            self.files = files
        }
    }

    public var writes: [BookWrite] = []
    public var deletedBookIds: [Int64] = []
    /// For undo: finished lines to be given back the date, basis and detail they had.
    var readingLinesPutBack: [ReadingLineBefore] = []
    /// When set, this batch is added to the journal as its newest: the one Undo
    /// reverses next. The journal keeps the newest `LibraryStore.journalLimit` batches.
    public var batch: Batch?
    /// When true, empties the journal: no earlier operation can be undone any more.
    public var clearsJournal = false
    /// When set, takes this batch out of the journal and every batch before it: an
    /// operation that cannot be undone has changed a book this batch is about.
    public var cutsJournalThrough: Int64?
    /// When true, takes the newest batch out of the journal, the one an undo has just
    /// reversed: the batch before it is then the newest.
    public var popsJournal = false
    /// When set, the library's folder pattern is stored (or, with no text, forgotten)
    /// in the same transaction as everything else.
    var folderPattern: FolderPatternWrite?

    struct FolderPatternWrite: Sendable {
        /// The pattern's text; nil stores none, which means the standard pattern.
        var text: String?
    }

    /// For undo of an import by copy: files under watch folders that are no longer
    /// imported. The inbox ledger's `imported` entries for them are deleted; an entry
    /// of another kind stays.
    var forgottenImports: [ForgottenImport] = []

    struct ForgottenImport: Sendable {
        var folderId: Int64
        /// As the folder's listing spells it.
        var path: String
    }

    /// For undo of a merge: entries the merge removed, put back under the ids they
    /// carry, and their file rows under theirs. The ids must be free. They are put
    /// back before anything else is done.
    var restoredBooks: [BookWrite] = []

    /// Sent records that become another book's, by their row ids. Made after
    /// `restoredBooks` and before any book is deleted, so that a record never goes
    /// with a book that is removed. A row that is no longer there is passed over.
    var sentRecordMoves: [SentRecordMove] = []

    struct SentRecordMove: Sendable {
        var recordIds: [Int64]
        var toBookId: Int64
    }

    /// Books put in collections. A membership that is already there stays, and one in
    /// a collection that no longer exists is passed over.
    var membershipsAdded: [Membership] = []
    /// Books taken out of collections.
    var membershipsRemoved: [Membership] = []

    /// Books put at the end of Up Next, in this order. One already there stays where it is.
    var upNextAdded: [Int64] = []
    /// Books taken out of Up Next.
    var upNextRemoved: [Int64] = []

    /// Sessions and answers of Readwise Books. Those an undone operation wrote go first.
    var readwise = ReadwiseWrites()
    /// Rules of shelves, each written where it still reads as it did.
    var shelfRules: [ShelfRuleChange] = []

    /// The order a book's parts are put in: its bookmarks and marks by time go with them.
    var partsMove: PartsMove?
    /// For undo of such an order: the marks it moved, which go back.
    var marksMovedBack: MarksMoved?

    struct Membership: Sendable {
        var collectionId: Int64
        var bookId: Int64
    }

    /// For a merge: the book the deleted entries were merged into. Their going is then
    /// written in the history as a merge into that book, not as books that left.
    var mergedInto: Int64?
    /// For a merge: what the kept book takes of the deleted entries. Their highlights and
    /// other people's marks of them all become its own.
    var merge: MergeSnapshot?
    /// For undo of a merge: the kept book, and what it took, which goes back.
    var unmerge: (keptId: Int64, merge: MergeSnapshot)?
    /// More for the history than the change shows of itself, written with it and, when
    /// the change records a batch, undone with it.
    public var events: [BookEvent] = []

    public struct Batch: Sendable {
        public var label: String
        public var moves: [MoveRecord]
        /// Opaque to the store; the service's undo data as JSON.
        public var snapshot: Data?
        /// False for an operation after which no earlier one can be undone (a change
        /// of folder layout, which moves every book): the journal then holds it alone.
        public var keepsEarlier = true

        public init(label: String, moves: [MoveRecord], snapshot: Data?) {
            self.label = label
            self.moves = moves
            self.snapshot = snapshot
        }
    }

    public init() {}
}

extension LibraryStore {
    /// Applies the change atomically. Returns the written books (with ids) in the
    /// order of `writes`, and the new batch id if a batch was recorded.
    ///
    /// Entries a merge removed are put back first (undo only), then sent records and
    /// collection memberships change hands; then
    /// deletions are made, then the writes, then the journal change. Deleting an id
    /// that is not in the database does nothing; updating one throws, and then nothing at
    /// all is changed.
    @discardableResult
    public func apply(_ change: LibraryChange) throws -> (books: [Book], batchId: Int64?) {
        try apply(change, snapshot: nil)
    }

    /// As `apply(_:)`, for a caller whose undo data must name books that this very change
    /// creates. When the change records a batch and `snapshot` is given, it is called inside
    /// the transaction with the written books (ids assigned, in the order of `writes`) and
    /// the marks that went with an order of parts, if the change has one. Its result is
    /// stored as the batch's snapshot in place of `change.batch.snapshot`.
    /// If it throws, nothing is changed.
    @discardableResult
    func apply(
        _ change: LibraryChange, snapshot makeSnapshot: (([Book], MarksMoved?) throws -> Data?)?
    ) throws -> (books: [Book], batchId: Int64?) {
        try dbQueue.write { db in
            // What this change does to the history. An undo writes nothing of its own:
            // it takes back what the operation it reverses wrote.
            let undoes = change.popsJournal
            let now = Date()
            var events = change.events
            if undoes, let undone = try Int64.fetchOne(db, sql: "SELECT MAX(id) FROM operationBatch") {
                try db.execute(sql: "DELETE FROM bookEvent WHERE batchId = ?", arguments: [undone])
                try Self.removeReadwise(ofBatch: undone, in: db)
            }
            for line in change.readingLinesPutBack {
                try Self.rewriteLine(id: line.id, at: line.at, basis: line.basis, detail: line.detail, in: db)
            }
            for restored in change.restoredBooks {
                var book = restored.book
                try book.insert(db)
                for var file in restored.files {
                    file.bookId = book.id
                    try file.insert(db)
                }
            }
            if let (keptId, merge) = change.unmerge { try Self.giveBack(merge, from: keptId, in: db) }
            if let keptId = change.mergedInto, let merge = change.merge {
                try Self.takeOver(from: change.deletedBookIds, merge, to: keptId, in: db)
            }
            for move in change.sentRecordMoves {
                for id in move.recordIds {
                    try db.execute(
                        sql: "UPDATE sentRecord SET bookId = ? WHERE id = ?", arguments: [move.toBookId, id])
                }
            }
            for membership in change.membershipsAdded {
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO collectionBook (collectionId, bookId)
                        SELECT ?, ? WHERE EXISTS (SELECT 1 FROM collection WHERE id = ?)
                        """,
                    arguments: [membership.collectionId, membership.bookId, membership.collectionId])
            }
            for membership in change.membershipsRemoved {
                try db.execute(
                    sql: "DELETE FROM collectionBook WHERE collectionId = ? AND bookId = ?",
                    arguments: [membership.collectionId, membership.bookId])
            }
            for id in change.upNextAdded {
                try db.execute(
                    sql: """
                        INSERT INTO upNext (bookId, position)
                        SELECT ?, (SELECT COALESCE(MAX(position), -1) + 1 FROM upNext)
                        WHERE NOT EXISTS (SELECT 1 FROM upNext WHERE bookId = ?)
                        """,
                    arguments: [id, id])
            }
            for id in change.upNextRemoved {
                try db.execute(sql: "DELETE FROM upNext WHERE bookId = ?", arguments: [id])
            }

            if !change.deletedBookIds.isEmpty {
                if !undoes {
                    let kept = try change.mergedInto.flatMap { try Book.fetchOne(db, key: $0) }
                    for leaving in try Book.fetchAll(db, keys: change.deletedBookIds) {
                        if let kept, let keptId = kept.id, let id = leaving.id {
                            events.append(
                                BookEvent(
                                    bookId: keptId, title: kept.title, authors: kept.authors, kind: .merged, at: now,
                                    detail: ["from": String(id), "title": leaving.title]))
                        } else {
                            events += BookEvent.between(leaving, nil, at: now)
                        }
                    }
                }
                try Book.deleteAll(db, keys: change.deletedBookIds)
            }

            var books: [Book] = []
            for write in change.writes {
                var book = write.book
                let before = undoes ? nil : try book.id.flatMap { try Book.fetchOne(db, key: $0) }
                if let was = write.bookBefore, let before, book.hasSameReading(as: was) { book.takeReading(of: before) }
                let formsBefore = undoes ? nil : try book.id.map { try Self.forms(ofBook: $0, in: db) }
                if book.id == nil {
                    try book.insert(db)
                } else {
                    try book.update(db)
                }
                try BookFile.filter(Column("bookId") == book.id).deleteAll(db)
                for var file in write.files {
                    if !write.restoresFileIds { file.id = nil }
                    file.bookId = book.id
                    try file.insert(db)
                }
                books.append(book)
                if !undoes {
                    var lines = BookEvent.between(
                        before, book, formsBefore: formsBefore, formsAfter: BookEvent.forms(of: write.files), at: now)
                    if let readings = write.readings, let id = book.id {
                        lines.removeAll { $0.kind == .started || $0.kind == .finished }
                        for reading in readings {
                            var detail: [String: String] = [:]
                            if reading.finished == nil { detail[BookEvent.dateUnknownKey] = "1" }
                            if let list = reading.list { detail[BookEvent.listKey] = list }
                            if let patronId = reading.patronId { detail[BookEvent.patronKey] = String(patronId) }
                            if let replaced = reading.replacing {
                                // The line keeps its place in the history and its batch: only its date changes.
                                try Self.rewriteLine(
                                    id: replaced, at: reading.finished ?? now, basis: reading.basis.rawValue,
                                    detail: detail, in: db)
                                continue
                            }
                            lines.append(BookEvent(
                                bookId: id, title: book.title, authors: book.authors, kind: .finished,
                                at: reading.finished ?? now, basis: reading.basis, detail: detail))
                        }
                    }
                    if let stop = write.stopLine {
                        for index in lines.indices where lines[index].kind == .didNotFinish {
                            lines[index].at = stop.at ?? now
                            lines[index].basis = .source
                            if stop.at == nil { lines[index].detail[BookEvent.dateUnknownKey] = "1" }
                            if let list = stop.list { lines[index].detail[BookEvent.listKey] = list }
                        }
                    }
                    events += lines
                }
            }

            for file in change.forgottenImports {
                try InboxEntryRecord
                    .filter(
                        Column("folderId") == file.folderId && Column("path") == file.path
                            && Column("state") == InboxEntryState.imported.rawValue)
                    .deleteAll(db)
            }

            if let pattern = change.folderPattern {
                try Self.setFolderPatternText(db, pattern.text)
            }

            // With the rows, or not at all: marks in the one order and parts in the other
            // would be at the wrong sound with nothing to show it.
            var marksMoved: MarksMoved?
            if let move = change.partsMove {
                marksMoved = try Self.moveMarks(move, in: db)
                try Self.list(move, in: db)
            }
            if let moved = change.marksMovedBack {
                try Self.moveMarksBack(moved, in: db)
                try Self.list(moved.move.inverse(), in: db)
            }
            // Whoever follows the list notes what it has followed by the library's id.
            if change.partsMove != nil || change.marksMovedBack != nil { _ = try Self.libraryId(in: db) }

            var batchId: Int64?
            if let batch = change.batch {
                let snapshot = try makeSnapshot.map { try $0(books, marksMoved) } ?? batch.snapshot
                batchId = try Self.replaceJournal(
                    db, label: batch.label, moves: batch.moves, snapshot: snapshot,
                    keepingEarlier: batch.keepsEarlier && !change.clearsJournal)
            } else if change.clearsJournal {
                try Self.clearJournal(db)
            } else if change.popsJournal {
                try Self.popJournal(db)
            } else if let through = change.cutsJournalThrough {
                try db.execute(sql: "DELETE FROM operationBatch WHERE id <= ?", arguments: [through])
            }
            try Self.record(events, batchId: batchId, in: db)
            try Self.write(change.readwise, batchId: batchId, in: db)
            try Self.write(change.shelfRules, in: db)
            return (books, batchId)
        }
    }
}

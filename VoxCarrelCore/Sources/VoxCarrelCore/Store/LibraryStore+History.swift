import Foundation
import GRDB

/// What kind of thing happened to a book. A name, not a closed list: a kind written by a
/// newer version, or by something added to the app, is kept and read back as it is.
public struct BookEventKind: RawRepresentable, Hashable, Codable, Sendable {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    /// The book came into the library, with files or as one held somewhere else.
    public static let added = BookEventKind(rawValue: "added")
    /// A form of the book the library did not have arrived: `format` says which.
    public static let formatAdded = BookEventKind(rawValue: "formatAdded")
    public static let formatRemoved = BookEventKind(rawValue: "formatRemoved")
    /// The book is held somewhere other than as files: `place` and `form` say where and as what.
    public static let held = BookEventKind(rawValue: "held")
    public static let noLongerHeld = BookEventKind(rawValue: "noLongerHeld")
    public static let started = BookEventKind(rawValue: "started")
    public static let finished = BookEventKind(rawValue: "finished")
    public static let markedUnread = BookEventKind(rawValue: "markedUnread")
    /// The book was given up on.
    public static let didNotFinish = BookEventKind(rawValue: "didNotFinish")
    /// Another entry was merged into this one: `title` and `from` say which.
    public static let merged = BookEventKind(rawValue: "merged")
    /// The book left the library.
    public static let removed = BookEventKind(rawValue: "removed")
}

/// One thing that happened to a book, kept for good: the book's history is the list of these.
public struct BookEvent: Equatable, Identifiable, Sendable {
    /// How the date is known.
    public enum Basis: String, Sendable {
        /// Recorded as it happened.
        case seen
        /// Worked out afterwards from a date the book carried (when it was added, started, finished).
        case recovered
        /// Read from somewhere that says when (a shop's date of purchase).
        case source
        /// Said by the owner.
        case byHand
    }

    public var id: Int64?
    /// The book it happened to. Kept when the book is gone: an id is never given twice.
    public var bookId: Int64
    /// The book's title and authors at the time, so that the line still reads after the book has left.
    public var title: String
    public var authors: [String]
    public var kind: BookEventKind
    public var at: Date
    public var basis: Basis
    /// What else the kind needs said, by name: `format`, `place`, `form`, `title`, `from`.
    public var detail: [String: String]
    /// The operation it was part of, while that operation can still be undone.
    public var batchId: Int64?

    public init(
        id: Int64? = nil, bookId: Int64, title: String, authors: [String] = [], kind: BookEventKind, at: Date,
        basis: Basis = .seen, detail: [String: String] = [:], batchId: Int64? = nil
    ) {
        self.id = id
        self.bookId = bookId
        self.title = title
        self.authors = authors
        self.kind = kind
        self.at = at
        self.basis = basis
        self.detail = detail
        self.batchId = batchId
    }
}

extension BookEvent {
    /// The forms of a book among its files: the kinds of its audio and of its ebooks, by
    /// their extension ("m4b", "epub"). Extras are not forms of the book.
    static func forms(of files: [BookFile]) -> Set<String> {
        Set(
            files.filter { $0.role != .extra }
                .map { URL(fileURLWithPath: $0.path).pathExtension.lowercased() }
                .filter { !$0.isEmpty })
    }

    /// What happened between a book as it was and as it is. `before` nil is a new book,
    /// `after` nil one that has gone. Forms given as nil are not compared: the files were
    /// not part of the change.
    static func between(
        _ before: Book?, _ after: Book?, formsBefore: Set<String>? = nil, formsAfter: Set<String>? = nil, at: Date
    ) -> [BookEvent] {
        guard let book = after ?? before, let id = book.id else { return [] }
        func event(_ kind: BookEventKind, at when: Date = at, _ detail: [String: String] = [:]) -> BookEvent {
            BookEvent(bookId: id, title: book.title, authors: book.authors, kind: kind, at: when, detail: detail)
        }
        func place(_ copy: ExternalCopy) -> [String: String] {
            var detail = ["place": copy.kind.rawValue, "form": copy.form.rawValue]
            if copy.kind == .other { detail["name"] = copy.placeTitle }
            if let holding = copy.holding { detail["holding"] = holding.rawValue }
            if let until = copy.until { detail["until"] = String(Int(until.timeIntervalSince1970)) }
            return detail
        }
        /// When the place says when it was bought or borrowed, that is when it happened.
        func held(_ copy: ExternalCopy) -> BookEvent {
            var line = event(.held, at: copy.since ?? at, place(copy))
            if copy.since != nil { line.basis = .source }
            return line
        }
        guard let after else { return [event(.removed)] }
        var events: [BookEvent] = []

        guard let before else {
            let forms = (formsAfter ?? []).sorted()
            events.append(event(.added, forms.isEmpty ? [:] : ["formats": forms.joined(separator: ",")]))
            events += after.externalCopies.map(held)
            switch after.readStatus {
            case .unread: break
            case .inProgress: events.append(event(.started, at: after.dateStarted ?? at))
            case .finished: events.append(event(.finished, at: after.dateFinished ?? at))
            case .didNotFinish: events.append(event(.didNotFinish))
            }
            return events
        }

        if let formsBefore, let formsAfter {
            events += formsAfter.subtracting(formsBefore).sorted().map { event(.formatAdded, ["format": $0]) }
            events += formsBefore.subtracting(formsAfter).sorted().map { event(.formatRemoved, ["format": $0]) }
        }
        // A copy is new when the place and form are, or when it is held there another way
        // than before (bought after being borrowed).
        var had: [String: Holding?] = [:]
        for copy in before.externalCopies { had[copy.identity] = copy.holding }
        let has = Set(after.externalCopies.map(\.identity))
        events += after.externalCopies.filter { copy in had[copy.identity].map { $0 != copy.holding } ?? true }.map(held)
        events += before.externalCopies.filter { !has.contains($0.identity) }.map { event(.noLongerHeld, place($0)) }
        if before.readStatus != after.readStatus {
            switch after.readStatus {
            case .unread: events.append(event(.markedUnread))
            case .inProgress: events.append(event(.started, at: after.dateStarted ?? at))
            case .finished: events.append(event(.finished, at: after.dateFinished ?? at))
            case .didNotFinish: events.append(event(.didNotFinish))
            }
        }
        return events
    }
}

extension LibraryStore {
    static func detail(_ text: String?) -> [String: String] {
        text.flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:]
    }

    static func event(from row: Row) -> BookEvent {
        let authors = (row["authors"] as String?).flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) }
        return BookEvent(
            id: row["id"], bookId: row["bookId"], title: row["title"], authors: authors ?? [],
            kind: BookEventKind(rawValue: row["kind"]), at: row["at"],
            basis: BookEvent.Basis(rawValue: row["basis"]) ?? .seen, detail: detail(row["detail"]), batchId: row["batchId"])
    }

    /// Writes events inside a transaction that is already open.
    static func record(_ events: [BookEvent], batchId: Int64? = nil, in db: Database) throws {
        func json<T: Encodable>(_ value: T) -> String? {
            (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) }
        }
        for event in events {
            try db.execute(
                sql: """
                    INSERT INTO bookEvent (bookId, title, authors, kind, at, basis, detail, batchId)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    event.bookId, event.title, json(event.authors) ?? "[]", event.kind.rawValue, event.at,
                    event.basis.rawValue, event.detail.isEmpty ? nil : json(event.detail), event.batchId ?? batchId,
                ])
        }
    }

    /// The forms of a book's files as the catalogue has them now, inside a transaction.
    static func forms(ofBook id: Int64, in db: Database) throws -> Set<String> {
        BookEvent.forms(of: try BookFile.filter(Column("bookId") == id).fetchAll(db))
    }

    /// Adds events to the history: for what the catalogue cannot see for itself (a book
    /// sent to a device, a file made anew). An event for a book that is not in the library
    /// is not kept.
    public func recordEvents(_ events: [BookEvent]) throws {
        try dbQueue.write { db in
            let known = try events.filter {
                try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM book WHERE id = ?)", arguments: [$0.bookId]) == true
            }
            try Self.record(known, in: db)
        }
    }

    /// A book's history, oldest first: its own events, and those of the entries that were
    /// merged into it.
    public func events(forBook bookId: Int64) throws -> [BookEvent] {
        try dbQueue.read { db in try Self.events(forBook: bookId, in: db) }
    }

    /// A book's history inside an open transaction: see `events(forBook:)`.
    static func events(forBook bookId: Int64, in db: Database) throws -> [BookEvent] {
        let ids = try bookIdsHeld(by: bookId, in: db)
        let marks = ids.map { _ in "?" }.joined(separator: ", ")
        return try Row.fetchAll(
            db, sql: "SELECT * FROM bookEvent WHERE bookId IN (\(marks)) ORDER BY at, id",
            arguments: StatementArguments(ids.sorted())
        ).map(Self.event(from:))
    }

    /// The ids a book's lines may be written under: its own, and those of the entries
    /// that were merged into it.
    static func bookIdsHeld(by bookId: Int64, in db: Database) throws -> Set<Int64> {
        var ids: Set<Int64> = [bookId]
        var frontier = [bookId]
        while let id = frontier.popLast() {
            let merged = try Row.fetchAll(
                db, sql: "SELECT detail FROM bookEvent WHERE bookId = ? AND kind = ?",
                arguments: [id, BookEventKind.merged.rawValue])
            for row in merged {
                let detail = Self.detail(row["detail"])
                if let from = detail["from"].flatMap(Int64.init), ids.insert(from).inserted { frontier.append(from) }
            }
        }
        return ids
    }

    /// Every event from a moment on, oldest first; all of them when no moment is given.
    public func events(since: Date? = nil) throws -> [BookEvent] {
        try dbQueue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM bookEvent WHERE at >= ? ORDER BY at, id",
                arguments: [since ?? Date(timeIntervalSince1970: 0)]
            ).map(Self.event(from:))
        }
    }

    /// Takes one line out of the history, at the owner's word.
    public func removeEvent(id: Int64) throws {
        try dbQueue.write { db in try db.execute(sql: "DELETE FROM bookEvent WHERE id = ?", arguments: [id]) }
    }

    /// Forgets everything that happened to a book, at the owner's word.
    public func forgetHistory(ofBook bookId: Int64) throws {
        try dbQueue.write { db in try db.execute(sql: "DELETE FROM bookEvent WHERE bookId = ?", arguments: [bookId]) }
    }
}

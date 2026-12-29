import Foundation
import GRDB

// Edits made while the drive the books are on is away.
//
// The catalogue is on this Mac, so it can be changed; the files cannot be reached, so
// they cannot. An edit made then is held: the catalogue takes the change at once, and
// the book is noted as having files that are behind. When the drive is back,
// `applyHeldEdits` writes the details into the files and files the books where they now
// belong, as one operation.
//
// A held edit cannot be undone: what Undo needs is a copy of the files as they were,
// which it keeps on the books' own drive.

extension LibraryStore {
    /// The books with changes waiting for their files, each with whether its cover is
    /// one of the changes.
    public func heldEdits() throws -> [Int64: Bool] {
        try dbQueue.read { db in
            var found: [Int64: Bool] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT bookId, coverChanged FROM heldEdit") {
                found[row["bookId"]] = row["coverChanged"]
            }
            return found
        }
    }

    func hold(bookId: Int64, coverChanged: Bool, now: Date) throws {
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO heldEdit (bookId, coverChanged, since) VALUES (?, ?, ?)
                    ON CONFLICT(bookId) DO UPDATE SET coverChanged = heldEdit.coverChanged OR excluded.coverChanged
                    """,
                arguments: [bookId, coverChanged, now])
        }
        // There is something new to write.
        try setSetting(Self.heldTried(bookId), nil)
    }

    /// Where it is noted what the files of a held book were when they could not be written.
    static func heldTried(_ bookId: Int64) -> String { "heldEdit.tried.\(bookId)" }

    func clearHeld(_ bookIds: [Int64]) throws {
        try dbQueue.write { db in
            for id in bookIds { try db.execute(sql: "DELETE FROM heldEdit WHERE bookId = ?", arguments: [id]) }
        }
        for id in bookIds { try setSetting(Self.heldTried(id), nil) }
    }
}

/// How catching up with held edits went.
public struct HeldEditsResult: Equatable, Sendable {
    /// Books whose files now have what the catalogue has.
    public var caughtUp: Int
    /// A sentence for each book that could not be written; it is still waiting.
    public var problems: [String]
}

extension LibraryService {
    /// How many books have changes waiting for their files.
    public func heldEditCount() throws -> Int {
        try store.heldEdits().count
    }

    /// Saves edits in the catalogue alone, because the files cannot be reached now.
    /// Each book that changed, and has files, is noted as waiting. An edit that
    /// changes nothing is reported as saved, as ever.
    func saveHeld(_ edits: [BookEdit], now: Date = Date()) throws -> [SaveOutcome] {
        var outcomes: [SaveOutcome] = []
        var changed: [Int64] = []
        for edit in edits {
            guard let book = try store.book(id: edit.bookId) else {
                outcomes.append(.failed(bookId: edit.bookId, reason: "That book is no longer in the library"))
                continue
            }
            // An order is in the files' names and numbers, and the catalogue cannot hold it alone.
            guard edit.audioOrder == nil else {
                outcomes.append(.failed(bookId: edit.bookId, reason: Self.describe(LibraryError.booksNotReachable)))
                continue
            }
            var metadata = edit.metadata
            metadata.durationSeconds = book.durationSeconds
            metadata.pageCount = book.pageCount
            guard !metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                outcomes.append(.failed(bookId: edit.bookId, reason: "A book needs a title"))
                continue
            }
            let saved = SaveOutcome.saved(bookId: edit.bookId, refiled: false, appOnlyFields: [], fileProblems: [])
            if metadata == book.metadata, edit.cover == .keep, edit.tags == book.tags, edit.rating == book.rating,
               edit.editionKind == book.editionKind, edit.editionSuffix == book.editionSuffix,
               edit.customValues == book.customValues {
                outcomes.append(saved)
                continue
            }
            var updated = book
            updated.metadata = metadata
            updated.editionSuffix = edit.editionSuffix
            updated.tags = edit.tags
            updated.rating = edit.rating
            updated.editionKind = edit.editionKind
            updated.customValues = edit.customValues
            // Undo would write the book as it was before an earlier operation, and this change
            // is in none it knows of: it goes no further back than here.
            var cut = LibraryChange()
            cut.cutsJournalThrough = try newestBatchInvolving(bookId: edit.bookId, files: [])
            if cut.cutsJournalThrough != nil { try store.apply(cut) }
            try store.update(updated)
            // The covers are kept beside the catalogue, on this Mac.
            switch edit.cover {
            case .keep: break
            case .remove: try? covers.remove(for: edit.bookId)
            case .set(let image): try? covers.set(image, for: edit.bookId)
            }
            // Only what goes into the files, or decides where they are filed, is owed
            // to them; and a book with no files is owed nothing.
            let owesFiles = metadata != book.metadata || edit.cover != .keep || edit.editionSuffix != book.editionSuffix
            // Nor is a book kept where its files are: they are never written to.
            if owesFiles, !book.keptOutside, try !store.files(bookId: edit.bookId).isEmpty {
                try store.hold(bookId: edit.bookId, coverChanged: edit.cover != .keep, now: now)
            }
            changed.append(edit.bookId)
            outcomes.append(saved)
        }
        return outcomes
    }

    /// Gives the files what the catalogue has, for every book with changes waiting:
    /// their details are written into them, a changed cover with them, and each book
    /// is filed where it now belongs. One operation. A book that could not be written
    /// is still waiting afterwards, and is tried again once something about its files is
    /// different: a file that can never be written would else be tried, told of and put on the
    /// list for Undo each time the library is opened. Does nothing while the books cannot be
    /// reached.
    @discardableResult
    public func applyHeldEdits() throws -> HeldEditsResult {
        guard store.booksAreReachable else { throw LibraryError.booksNotReachable }
        let held = try store.heldEdits()
        var edits: [BookEdit] = []
        var gone: [Int64] = []
        for (id, coverChanged) in held.sorted(by: { $0.key < $1.key }) {
            guard let book = try store.book(id: id) else {
                gone.append(id)
                continue
            }
            if let tried = try store.setting(LibraryStore.heldTried(id)), try tried == filesAsTheyAre(id) { continue }
            var cover = CoverChange.keep
            if coverChanged { cover = covers.image(for: id).map(CoverChange.set) ?? .remove }
            edits.append(BookEdit(book: book, cover: cover))
        }
        try store.clearHeld(gone)
        guard !edits.isEmpty else { return HeldEditsResult(caughtUp: 0, problems: []) }
        forcedWrites = Set(edits.map(\.bookId))
        catchingUp = held
        defer {
            forcedWrites = []
            catchingUp = [:]
        }
        let outcomes = try save(edits) { count, _ in
            count == 1 ? "Catch up 1 book with changes made while its drive was away"
                : "Catch up \(count) books with changes made while their drive was away"
        }
        var result = HeldEditsResult(caughtUp: 0, problems: [])
        var done: [Int64] = []
        for outcome in outcomes {
            switch outcome {
            case .saved(let bookId, _, _, let problems):
                // Only those asked for: an edition named afresh beside them was not waiting.
                if held[bookId] != nil {
                    // One that is not there at all has nothing to catch up with.
                    if let problem = problems.first(where: { !$0.isNote }), try holdsAFileNotWritten(bookId) {
                        let title = (try? store.book(id: bookId))??.title ?? "A book"
                        result.problems.append("“\(title)” is still waiting: \(problem.file): \(problem.reason)")
                        try store.setSetting(LibraryStore.heldTried(bookId), filesAsTheyAre(bookId))
                        continue
                    }
                    done.append(bookId)
                    result.caughtUp += 1
                }
            case .failed(let bookId, let reason):
                let title = (try? store.book(id: bookId))??.title ?? "A book"
                result.problems.append("“\(title)” is still waiting: \(reason)")
            }
        }
        try store.clearHeld(done)
        return result
    }

    /// What decides whether a book's files can be written, as a text to compare: each file and
    /// its folder, when either was last changed in any way, and whether this Mac may write there.
    private func filesAsTheyAre(_ bookId: Int64) throws -> String {
        try store.files(bookId: bookId).flatMap { row -> [String] in
            let url = store.url(for: row)
            return [url, url.deletingLastPathComponent()].map {
                var info = stat()
                guard lstat($0.path, &info) == 0 else { return "-" }
                return "\(info.st_size) \(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec) \(info.st_flags) \(access($0.path, W_OK))"
            }
        }.joined(separator: "|")
    }

    /// Whether a file of the book that could not be written is there, or may be.
    private func holdsAFileNotWritten(_ bookId: Int64) throws -> Bool {
        try store.files(bookId: bookId).contains { $0.writeProblem != nil && !isTrulyMissing(store.url(for: $0)) }
    }
}

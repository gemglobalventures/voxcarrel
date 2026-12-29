import Foundation

/// What the newest batch of the journal allows, as `undoLabel` worked it out: kept
/// while that batch is the newest.
struct KeptUndo {
    /// The batch, by its id and when it was made: an id can be given again once the
    /// batch that had it is undone.
    var stamp: BatchStamp
    var label: String?
    /// The books it changed, each with the title it had before.
    var books: [(id: Int64, titleBefore: String?)]
}

extension LibraryService {
    /// What the journal holds, as far as undo is concerned.
    enum RecordedOperation {
        case none
        /// A batch that can be undone, with its undo data (nil for a batch recorded
        /// without any, by the older `recordBatch`).
        case undoable(OperationBatch, OperationSnapshot?)
        /// A batch that this code cannot undo: its undo data cannot be read or was
        /// written by a newer version, or its files are not in this library (the library
        /// folder was copied or moved since).
        case unusable(OperationBatch)
    }

    func recordedOperation() throws -> RecordedOperation {
        var lookedAtFiles = false
        return try recordedOperation(lookedAtFiles: &lookedAtFiles)
    }

    /// As above. `lookedAtFiles` is set when the answer rests on the files the
    /// catalogue records now, and not on the batch alone.
    func recordedOperation(lookedAtFiles: inout Bool) throws -> RecordedOperation {
        guard let batch = try store.lastBatch() else { return .none }
        var snapshot: OperationSnapshot?
        if let data = batch.snapshot {
            guard let usable = OperationSnapshot.usable(from: data) else { return .unusable(batch) }
            snapshot = usable
        }
        // Every transfer an operation makes ends inside the library. Paths are recorded
        // in full, so a batch whose destinations are elsewhere describes another folder,
        // and undoing it would move files there, not here.
        guard batch.moves.allSatisfy({ layout.relativeComponents(of: URL(fileURLWithPath: $0.to)) != nil })
        else { return .unusable(batch) }
        // The same goes for the files undo would write into, which an operation that
        // moved nothing (an edit of the tags, a repair of length headers) also names in full.
        if let snapshot, try !writesOnlyToThisLibrary(snapshot, lookedAtFiles: &lookedAtFiles) { return .unusable(batch) }
        return .undoable(batch, snapshot)
    }

    /// Whether every file that undoing `snapshot` would write into (to put tags back,
    /// a length header, or a mended file) belongs to this library: it is inside the
    /// library folder, or it is a file of the same book that this library records where it was found.
    private func writesOnlyToThisLibrary(_ snapshot: OperationSnapshot, lookedAtFiles: inout Bool) throws -> Bool {
        for book in snapshot.books {
            let paths = book.fileStates.map(\.pathAfter) + book.headerRepairs.map(\.pathAfter)
                + book.audioMends.map(\.path)
            let outside = paths.filter { layout.relativeComponents(of: URL(fileURLWithPath: $0)) == nil }
            guard !outside.isEmpty else { continue }
            lookedAtFiles = true
            // Files left where they were found are recorded by their whole path.
            let known = Set(
                (try store.files(bookId: book.bookId) + book.filesBefore).filter { $0.path.hasPrefix("/") }
                    .map { Self.comparablePath(store.url(for: $0)) })
            guard outside.allSatisfy({ known.contains(Self.comparablePath(URL(fileURLWithPath: $0))) })
            else { return false }
        }
        return true
    }

    /// The label of the operation that `undoLast` would reverse, or nil.
    ///
    /// Inside `BookScope.visible` a label that names a book which is hidden now says
    /// "1 book" in place of its title: "Edit 1 book".
    ///
    /// The window asks after every change, and a batch can hold every file of the
    /// library: what the newest batch allows is worked out once and kept until another
    /// batch is the newest (`keptUndo`).
    public func undoLabel() throws -> String? {
        guard let stamp = try store.newestBatchStamp() else { return nil }
        let kept: KeptUndo
        if let earlier = keptUndo, earlier.stamp == stamp {
            kept = earlier
        } else {
            var lookedAtFiles = false
            switch try recordedOperation(lookedAtFiles: &lookedAtFiles) {
            case .undoable(let batch, let snapshot):
                kept = KeptUndo(
                    stamp: stamp, label: batch.label,
                    books: (snapshot?.books ?? []).map { ($0.bookId, $0.bookBefore?.title) })
            case .none, .unusable:
                kept = KeptUndo(stamp: stamp, label: nil, books: [])
            }
            // An answer that rests on where the catalogue has files now is not kept.
            keptUndo = lookedAtFiles ? nil : kept
        }
        guard let label = kept.label else { return nil }
        guard BookScope.visibleOnly, !kept.books.isEmpty else { return label }
        let hidden = Dictionary(
            try store.hiddenBooks().compactMap { book in book.id.map { ($0, book) } }, uniquingKeysWith: { first, _ in first })
        guard !hidden.isEmpty else { return label }
        var named = label
        for book in kept.books {
            guard let current = hidden[book.id] else { continue }
            // The title it had when the operation was named, and the one it has now:
            // the longer first, since one may be the start of the other.
            let titles = [book.titleBefore, current.title]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .sorted { $0.count > $1.count }
            for name in titles {
                named = named.replacingOccurrences(of: name, with: "1 book")
            }
        }
        return named
    }

    /// The current rows each row of a snapshot may be, as indices into `current`.
    ///
    /// `snapshot` is every row to be written back into the book whose rows are `current`:
    /// for a merge, the kept entry's rows and those of every removed entry together, since
    /// after the merge all of them are rows of the kept book. Each is matched to the
    /// current row of the same file: the one that holds the same id, or whose path, once
    /// the undone moves are reversed, is the snapshot row's. Only when that is one row is
    /// matching certain.
    func currentRows(for snapshot: [BookFile], current: [BookFile], paths: UndoPaths) -> [[Int]] {
        // A row whose id still holds is the same row: no path need be looked at for it.
        var byId: [Int64: Int] = [:]
        for (index, row) in current.enumerated() { if let id = row.id { byId[id] = index } }
        let known = snapshot.map { row in row.id.flatMap { byId[$0] } }
        guard known.contains(nil) else { return known.map { $0.map { [$0] } ?? [] } }
        let movedBack = paths.movedBack
        let after = current.map { row -> String in
            let path = paths.comparable(store.url(for: row))
            return movedBack[path].map { paths.comparable(URL(fileURLWithPath: $0)) } ?? path
        }
        return zip(snapshot, known).map { row, index in
            if let index { return [index] }
            let path = paths.comparable(store.url(for: row))
            return current.indices.filter { after[$0] == path }
        }
    }

    /// The earlier prints each row of a snapshot is written back with. The rows go back
    /// whole, so the print of an undone mend goes back with them (`BookFile.restorePrint`),
    /// but the list of earlier prints is not taken back: it is as it is now, with the
    /// snapshot's own entries it lacks.
    ///
    /// `candidates` is what `currentRows` gives for them. When that is one row, it is
    /// the one, and its list comes first (it is the newer). When it is none or several,
    /// matching is not certain: the row's own list comes first, then those of the current
    /// rows it might be (or, with no candidate, of the current rows that no snapshot row
    /// has certainly): nothing is lost, and at worst a file is known by a print of
    /// another file of its own book. Each list is capped (`BookFile.capped`).
    ///
    /// - Returns: A list for each row of `snapshot`, in its order.
    func earlierPrintsKept(for snapshot: [BookFile], current: [BookFile], candidates: [[Int]]) -> [[String]] {
        var claimed = Set<Int>()
        for found in candidates where found.count == 1 { claimed.insert(found[0]) }
        let unclaimed = current.indices.filter { !claimed.contains($0) }
        return snapshot.enumerated().map { index, row in
            let found = candidates[index]
            if found.count == 1 {
                let now = current[found[0]].earlierPrints
                return BookFile.capped(
                    BookFile.joinedPrints(now, row.earlierPrints), keeping: row.earlierPrints.last ?? now.last)
            }
            let others = found.isEmpty ? unclaimed : found
            return BookFile.capped(
                others.reduce(row.earlierPrints) { BookFile.joinedPrints($0, current[$1].earlierPrints) },
                keeping: row.earlierPrints.last)
        }
    }

    /// What every row `undoLast` writes back keeps of what is known now: its earlier
    /// prints, what was filled with silence, and what a listen found, where the listen
    /// describes the file as it is before the undo. One of each for each row of each book of the snapshot, and for each file
    /// of each entry a merge removed (in order, flattened). Read before any file is touched.
    /// A book none of whose current rows holds either has nothing to join, and no file or
    /// path is looked at for it, unless its files were mended.
    ///
    /// Undo writes tags back, which are no sound, so a listen that holds right before a
    /// file is written holds after it (`putBack`). A file whose length header it puts back
    /// is left out, and so is a mended one, for which what its row is now is kept whole: it
    /// is the file's still if the file has to be left mended. So is a copy that undo
    /// deletes: the file the row then names is the original, which is not the file that was listened to.
    func knownToKeep(
        books: [BookSnapshot], merge: MergeSnapshot?, paths: UndoPaths
    ) throws -> (byBook: [Int64: [KeptOfFile]], ofRemoved: [KeptOfFile]) {
        var byBook: [Int64: [KeptOfFile]] = [:]
        var ofRemoved: [KeptOfFile] = []
        let removedFiles = merge?.removed.flatMap(\.files) ?? []
        let holding = try store.booksHoldingPrintsOrListens()
        for (position, book) in books.enumerated() where book.bookBefore != nil {
            // After a merge the removed entries' files are rows of the kept book (the first).
            let rows = book.filesBefore + (position == 0 ? removedFiles : [])
            let all: [KeptOfFile]
            if holding.contains(book.bookId) || !book.audioMends.isEmpty {
                let current = try store.files(bookId: book.bookId)
                let candidates = currentRows(for: rows, current: current, paths: paths)
                let prints = earlierPrintsKept(for: rows, current: current, candidates: candidates)
                let mended = Set(book.audioMends.map(\.path))
                let repaired = mended.union(book.headerRepairs.map(\.pathAfter))
                let listens = current.map { row -> FileListen? in
                    guard let listen = row.checked?.listen else { return nil }
                    let url = store.url(for: row)
                    return !repaired.contains(url.path) && !paths.isCopyToDelete(url) && listen.describes(fileAt: url)
                        ? listen : nil
                }
                all = zip(prints, candidates).map { prints, found in
                    let now = found.count == 1 ? found[0] : nil
                    return KeptOfFile(
                        earlierPrints: prints, listen: now.flatMap { listens[$0] },
                        now: now.map { current[$0] }.flatMap { row in
                            let url = store.url(for: row)
                            return mended.contains(url.path) || paths.isCopyToDelete(url) ? nil : row
                        },
                        mended: now.map { current[$0] }.flatMap { mended.contains(store.url(for: $0).path) ? $0 : nil })
                }
            } else {
                all = rows.map { KeptOfFile(earlierPrints: BookFile.capped($0.earlierPrints, keeping: $0.earlierPrints.last)) }
            }
            byBook[book.bookId] = Array(all.prefix(book.filesBefore.count))
            if position == 0 { ofRemoved = Array(all.dropFirst(book.filesBefore.count)) }
        }
        return (byBook, ofRemoved)
    }

    /// Gives a row that undo writes back what is known of its file since. `rewritten` is
    /// what `undoFiles` gave: a file it only moved, or could not write, has the size and
    /// date it had, and the listen keeps its own.
    private func putBack(_ kept: KeptOfFile, to row: inout BookFile, rewritten: [String: FileRewrite]) {
        row.earlierPrints = kept.earlierPrints
        if let now = kept.now?.checked, now.filled != row.checked?.filled {
            // A row that was not known of keeps nothing else: the file has still to be read.
            if row.checked == nil { row.checked = FileChecked(size: now.size, modified: now.modified, findings: []) }
            row.checked?.filled = now.filled
        }
        guard let listen = kept.listen else { return }
        let carried = rewritten[store.url(for: row).path].map { listen.carried(over: $0) } ?? listen
        row.checked = .keeping(carried, with: row.checked)
    }

    /// What comparing a book's files as its parts found holds again where each mended file was
    /// put back and no other changed meanwhile: the note of what the files were then, on the
    /// first of them, is made for what they are now. Otherwise it stays as it was, and the next
    /// Check Files compares them again.
    private func keepComparison(of files: inout [BookFile], before: [BookFile], _ mends: [String: UndoneMend]) {
        guard let first = files.firstIndex(where: { $0.role == .audio }), let key = files[first].checked?.partsKey,
              let layout = partsLayout(of: before)
        else { return }
        let then = partsKey(layout) { [store] file in
            let url = store.url(for: file)
            return mends[url.path]?.rewrite?.before ?? QuickFileStamp(of: url)
        }
        guard then == key else { return }
        files[first].checked?.partsKey = partsKey(layout) { [store] file in
            let url = store.url(for: file)
            return mends[url.path]?.rewrite?.after ?? QuickFileStamp(of: url)
        }
    }

    /// Reverses the most recent import or edit. Returns its label. (A change of folder
    /// layout is reversed by `undoLayoutChange`, which see.)
    ///
    /// Works in this order: the files are moved back, all or nothing; the tags inside
    /// them are put back, the length headers a repair rewrote, and the audio files a mend
    /// changed; the database is
    /// restored in one transaction; the restored books' lengths are checked against
    /// their files (`checkLengths`); and last the stored covers are put back and the
    /// undo data deleted.
    ///
    /// A copy the operation made is deleted only while the original still exists;
    /// otherwise it is moved to where the original was. An original under a watch
    /// folder is no longer remembered as imported, in the same transaction as the rest:
    /// it arrives in the inbox again.
    ///
    /// A merge of entries is undone whole: the entries it removed come back under their
    /// own ids with their details, file rows, covers, collections and sent records, the
    /// kept book is exactly the entry it was (read status and external copies included),
    /// and every file whose tags the merge wrote is put back byte for byte.
    ///
    /// For every other operation,
    /// only what the operation changed is restored: a book's read status and dates (unless
    /// the operation was about them, as bringing in a reading history is), and
    /// its external copies (where else it is owned), stay as they are now, except that
    /// the Audible copies' item ID follows the ASIN back when undo changes it to another
    /// one (a book that goes back to having none leaves its copies their ID). A book
    /// with a file missing from disk stays (or becomes) flagged as needing attention.
    ///
    /// An undo of bringing in a reading history puts each book's reading state back as it
    /// was before: its read status, dates and rating.
    ///
    /// - Throws: `LibraryError.nothingToUndo` when there is nothing recorded, or what is
    ///   recorded cannot be undone by this code (it is then forgotten);
    ///   `LibraryError.undoBlocked` when the files could not be put back, in which case
    ///   nothing at all has been changed (files, tags, database, journal) and the call can
    ///   simply be made again once the obstacle is gone; `LibraryError.undoCutShort` when some
    ///   of the files may be back and others not. If the database commit itself
    ///   fails its error is thrown; the files are then already back, and the call can be
    ///   retried.
    @discardableResult
    public func undoLast() throws -> String { try undoLastReporting().label }

    /// As `undoLast`, and says which mended files were left as they are: one that has changed
    /// since it was mended, is not there though its library can be read, or cannot be shown
    /// to come back byte for byte is not touched, and its row says what it is. The rest of
    /// the operation is undone.
    ///
    /// A mended file that cannot be put back now, but may be later (it or its drive cannot
    /// be read, or it is locked), stops the undo: the operation is kept, and so is what
    /// undoes it. `LibraryError.undoBlocked` when nothing was put back, or
    /// `LibraryError.undoUnfinished` when some files were; those count as undone when it
    /// is called again.
    @discardableResult
    public func undoLastReporting() throws -> UndoReport {
        try refuseWhileLayoutChangeIsInterrupted()
        let work = try startWork()
        defer { withExtendedLifetime(work) {} }
        let batch: OperationBatch
        let snapshot: OperationSnapshot?
        switch try recordedOperation() {
        case .none:
            throw LibraryError.nothingToUndo  // U1
        case .unusable:
            var change = LibraryChange()
            change.clearsJournal = true
            try store.apply(change)
            forgetUndoData()
            throw LibraryError.nothingToUndo
        case .undoable(let recorded, let data):
            // A change of folder layout moved whole folders, and is undone its own way.
            if let data, let saved = data.layoutChange {
                return UndoReport(label: try undoLayoutChange(recorded, token: data.token, saved))
            }
            // A change to the list of genres touched no file, and is undone its own way.
            if let saved = data?.genreList {
                return UndoReport(label: try undoGenreListChange(recorded, saved, shelfRules: data?.shelfRules ?? []))
            }
            batch = recorded
            snapshot = data
        }

        // What the rows keep of what is known now, read now: a read that fails stops the
        // undo before any file is touched, and changes nothing.
        let (keptByBook, keptOfRemoved) = try knownToKeep(
            books: snapshot?.books ?? [], merge: snapshot?.merge, paths: UndoPaths(batch.moves))

        // An order of parts that had no marks to move, in a book that has some now: they were
        // made in that order.
        let markedSince = try snapshot?.partsOrdered.flatMap { try store.hasMarksByTime(bookId: $0.bookId) ? $0 : nil }

        // Mended audio files first, each byte for byte or not at all. Where one cannot be
        // put back now but may be later, the operation is kept, and what would undo it.
        var report = UndoReport(label: batch.label)
        var mends: [String: UndoneMend] = [:]
        for mend in snapshot?.books.flatMap(\.audioMends) ?? [] {
            do {
                // As for a write: the size and date are noted at once, so that what is written
                // into the file from outside later is not taken for what it was.
                let noted = try FileRewrite.noting(URL(fileURLWithPath: mend.path)) {
                    try undoMend(mend, token: snapshot?.token ?? "")
                }
                var made = UndoneMend(state: mend, undone: false)
                switch noted.value {
                case .undone:
                    made.undone = true
                    if let before = mend.stampBefore, let now = noted.rewrite?.after {
                        made.rewrite = FileRewrite(before: before, after: now)
                    }
                case .left(let reason):
                    made.isGone = reason == .notThere
                }
                mends[mend.path] = made
            } catch {
                let why = "\"\((mend.path as NSString).lastPathComponent)\" could not be put back as it was: "
                    + Self.describeMend(error)
                throw mends.values.contains(where: \.undone)
                    ? LibraryError.undoUnfinished(why) : LibraryError.undoBlocked(why)
            }
        }

        // U3, U4: files back, all or nothing, then their tags (best effort).
        let rewritten: [String: FileRewrite]
        do {
            rewritten = try undoFiles(
                batch.moves, states: snapshot?.books.flatMap(\.fileStates) ?? [], token: snapshot?.token ?? "",
                notingMoves: true)
        } catch let error as LibraryError {
            throw error
        } catch OrganiserError.rollbackIncomplete(let cause, let outstanding) {
            throw LibraryError.undoCutShort(
                Self.describe(OrganiserError.rollbackIncomplete(cause: cause, outstanding: outstanding)), canTryAgain: true)
        } catch {
            throw LibraryError.undoBlocked(Self.describe(error))
        }

        // Length headers a repair rewrote are put back, each file only when that makes it
        // byte for byte what it was. Best effort, as for tags: a file that has changed
        // since, or cannot be written, stays repaired, and is recorded as it is.
        var stillRepaired = Set<String>()
        for repair in snapshot?.books.flatMap(\.headerRepairs) ?? [] {
            do {
                try headerRepair.restore(repair, at: URL(fileURLWithPath: repair.pathAfter))
            } catch {
                stillRepaired.insert(repair.pathAfter)
            }
        }

        // U5: this batch leaves the journal; the one before it is then the newest.
        var change = LibraryChange()
        change.popsJournal = true
        // A merge joined the entries' read status and where else they are owned: undoing
        // it puts those back with the rest, for the kept book as for the others.
        let merge = snapshot?.merge
        // Not part of undo either: whether a book is hidden. An entry a merge removed
        // comes back hidden when the book it was merged into is hidden now.
        var keptIsHidden = false
        for book in snapshot?.books ?? [] {
            if var before = book.bookBefore {
                if let current = try store.book(id: book.bookId) {
                    before.isHidden = current.isHidden
                    keptIsHidden = keptIsHidden || current.isHidden
                    // Nor which other editions it is tied to.
                    before.workKey = current.workKey
                }
                // Not part of undo: where the reader is with the book, unless the
                // operation was about that.
                if merge == nil, let current = try store.book(id: book.bookId) {
                    if snapshot?.restoresReading != true {
                        before.readStatus = current.readStatus
                        before.dateStarted = current.dateStarted
                        before.dateFinished = current.dateFinished
                    }
                    // Nor where else the book is owned: it keeps the copies it has now.
                    // But a book that goes back to having no files must stay owned
                    // somewhere, so if it has since lost every copy it gets back the
                    // ones it had.
                    // (Copies a newer version recorded, which this one cannot read,
                    // are always the ones the book has now.)
                    let copiesBefore = before.externalCopies
                    before.storedCopies = current.storedCopies
                    if book.filesBefore.isEmpty && current.externalCopies.isEmpty {
                        before.externalCopies = copiesBefore
                    }
                    // The ASIN does go back, and the Audible copies' IDs with it; but a
                    // book that goes back to having no ASIN leaves its copies theirs.
                    if !(before.asin ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Self.keepAudibleIdInStep(&before, asinBefore: current.asin)
                    }
                }
                // A book with a file missing needs attention whatever it was before.
                if book.filesBefore.contains(where: {
                    !FileManager.default.fileExists(atPath: store.url(for: $0).path)
                }) {
                    before.needsAttention = true
                }
                let kept = keptByBook[book.bookId] ?? []
                var files = book.filesBefore.enumerated().map { index, row -> BookFile in
                    var row = row
                    // The prints the file has been known by since stay with it, and the listen.
                    if index < kept.count { putBack(kept[index], to: &row, rewritten: rewritten) }
                    // It holds for the file as it was then, and is found again if need be.
                    row.lengthUnmeasured = nil
                    row.lengthMeasured = nil
                    let path = store.url(for: row).path
                    if stillRepaired.contains(path) { row.lengthProblem = nil }
                    if let mend = mends[path] {
                        if mend.undone {
                            row.restorePrint(to: mend.state.printBefore)
                            // Byte for byte the file it was, so what was known of it holds again.
                            row.checked = mend.rewrite.flatMap { row.checked?.again($0) }
                        } else {
                            report.leftMended.append(
                                .init(fileId: row.id, name: store.url(for: row).lastPathComponent, isGone: mend.isGone))
                            if index < kept.count, let now = kept[index].mended {
                                row.contentPrint = now.contentPrint
                                row.checked = now.checked
                            }
                        }
                    }
                    return row
                }
                if !book.audioMends.isEmpty { keepComparison(of: &files, before: book.filesBefore, mends) }
                // The length a mend put right stays with a file that is left mended.
                if book.audioMends.contains(where: { mends[$0.path]?.undone == false }),
                   let current = try store.book(id: book.bookId), current.durationSeconds != before.durationSeconds {
                    before.durationSeconds = measuredLength(of: files) ?? current.durationSeconds
                }
                var write = LibraryChange.BookWrite(book: before, files: files)
                write.restoresFileIds = true
                change.writes.append(write)
            } else {
                change.deletedBookIds.append(book.bookId)
            }
        }
        // Readings the operation gave another date get back the one they had.
        change.readingLinesPutBack = snapshot?.readingLinesBefore ?? []
        // Books it put in Up Next leave it again.
        change.upNextRemoved = snapshot?.upNextAdded ?? []
        // Books it took out of Up Next go back, at the end.
        change.upNextAdded = snapshot?.upNextRemoved ?? []
        // Sessions and answers it changed or took away are as they were.
        change.readwise.sessions = snapshot?.sessionsBefore ?? []
        change.readwise.answers = snapshot?.answersBefore ?? []
        // Marks that went with the parts of a book go back with them.
        change.marksMovedBack = snapshot?.marksMoved
        if let markedSince, let book = snapshot?.books.first(where: { $0.bookId == markedSince.bookId }) {
            // Only now is each file where its row from before has it, on a second attempt too.
            let found = try partsMove(markedSince, rows: book.filesBefore)
            change.marksMovedBack = found.move.map { MarksMoved(move: $0, highlights: [], others: []) }
            report.marksLeft = found.withoutLength
        }
        // Rules that followed a person to another name go back with them.
        change.shelfRules = (snapshot?.shelfRules ?? []).map(\.undone)
        // The entries a merge removed come back under their own ids, with their file
        // rows, their collections and their sent records; and the kept book leaves the
        // collections the merge put it in.
        var offset = 0
        for removed in merge?.removed ?? [] {
            defer { offset += removed.files.count }
            guard let id = removed.book.id else { continue }
            var book = removed.book
            if keptIsHidden { book.isHidden = true }
            if removed.files.contains(where: { !FileManager.default.fileExists(atPath: store.url(for: $0).path) }) {
                book.needsAttention = true
            }
            let files = removed.files.enumerated().map { index, row -> BookFile in
                var row = row
                if offset + index < keptOfRemoved.count { putBack(keptOfRemoved[offset + index], to: &row, rewritten: rewritten) }
                row.lengthUnmeasured = nil
                row.lengthMeasured = nil
                return row
            }
            change.restoredBooks.append(LibraryChange.BookWrite(book: book, files: files))
            change.sentRecordMoves.append(.init(recordIds: removed.sentRecordIds, toBookId: id))
            change.membershipsAdded += removed.collectionIds.map { .init(collectionId: $0, bookId: id) }
        }
        if let merge, let keptId = snapshot?.books.first?.bookId {
            change.unmerge = (keptId, merge)
            change.membershipsRemoved = merge.collectionsJoined.map { .init(collectionId: $0, bookId: keptId) }
        }
        // The originals of an import by copy are not imported any more.
        let copied = batch.moves.filter(\.wasCopy).map { URL(fileURLWithPath: $0.from) }
        if !copied.isEmpty {
            let folders = try store.watchFolders()
            change.forgottenImports = copied.compactMap { url in
                Self.ledgerPlace(of: url, among: folders).map {
                    LibraryChange.ForgottenImport(folderId: $0.0.id, path: $0.1.path)
                }
            }
        }
        try beforeCommit?()
        try stopIfTakenOver()
        // The files are back already, and behind the catalogue whether this is written or not.
        for (id, coverChanged) in snapshot?.caughtUp ?? [:] { try store.hold(bookId: id, coverChanged: coverChanged, now: Date()) }
        try store.apply(change)

        // What has been learnt since about the length of the restored books' files, and
        // the correction made of a length a wrong header gave, must not go back with the
        // rest: the books are checked again as the launch check would, headers included.
        let restoredIds = (snapshot?.books ?? []).filter { $0.bookBefore != nil }.map(\.bookId)
            + (merge?.removed ?? []).compactMap(\.book.id)
        for bookId in restoredIds {
            guard let restored = try? store.book(id: bookId),
                  let rows = try? store.files(bookId: bookId),
                  rows.allSatisfy({ FileManager.default.fileExists(atPath: store.url(for: $0).path) })
            else { continue }
            _ = try? checkLengths(of: restored, files: rows, lookingAtHeaders: true)
        }

        // U6: the database is restored; what is left cannot fail the undo.
        if let snapshot {
            for book in snapshot.books {
                if book.bookBefore != nil, let name = book.storedCoverBefore {
                    // A saved image that has gone missing leaves the cover as it is.
                    if let image = undoImage(named: name, token: snapshot.token) {
                        try? covers.set(image, for: book.bookId)
                    }
                } else {
                    // The book had no stored cover, or did not exist.
                    try? covers.remove(for: book.bookId)
                }
            }
            for removed in snapshot.merge?.removed ?? [] {
                guard let id = removed.book.id else { continue }
                if let name = removed.storedCover, let image = undoImage(named: name, token: snapshot.token) {
                    try? covers.set(image, for: id)
                } else {
                    try? covers.remove(for: id)
                }
            }
        }
        report.undidNothing = !report.leftMended.isEmpty && !mends.values.contains(where: \.undone) && batch.moves.isEmpty
            && (snapshot?.books ?? []).allSatisfy { $0.fileStates.isEmpty && $0.headerRepairs.isEmpty }
        forgetUndoData()
        refreshDetailsFiles(
            ofBooks: (snapshot?.books.map(\.bookId) ?? []) + (merge?.removed.compactMap(\.book.id) ?? []))
        return report
    }

    /// Removes the undo data of every operation the journal no longer holds: all of
    /// it when the journal is empty, and after an undo that of the operation undone.
    func forgetUndoData() {
        discardUndoData(except: nil)
        let fm = FileManager.default
        if let left = try? fm.contentsOfDirectory(atPath: layout.undoFolder.path), left.isEmpty {
            try? fm.removeItem(at: layout.undoFolder)
        }
    }

    /// The labels of the operations Undo would reverse, the next first.
    public func undoLabels() throws -> [String] {
        try store.batches().map(\.label)
    }
}

/// What undoing an operation came to.
public struct UndoReport: Equatable, Sendable {
    /// A mended file that undo did not put back: it is as it was found.
    public struct LeftMended: Equatable, Sendable {
        /// The file's row, once the operation is undone.
        public var fileId: Int64?
        /// The file's name.
        public var name: String
        /// True when no file was there.
        public var isGone = false
    }

    /// The label of the operation that was undone.
    public var label: String
    /// The files that were left mended: each has changed since it was mended, was not
    /// there, or could not be shown to come back as it was. The rest was undone.
    public var leftMended: [LeftMended] = []
    /// True when there was nothing in the operation but files that were left.
    public var undidNothing = false
    /// Set when the parts of a book went back and the marks made since they were put in order
    /// could not go with them: the name of the part whose length could not be read.
    public var marksLeft: String?
}

/// What undoing the mend of one file came to.
private struct UndoneMend {
    var state: AudioMendState
    /// The file is byte for byte what it was before the mend.
    var undone: Bool
    /// The size and date it had right before the mend, and those it has now; nil when the
    /// mend was not undone, or they are not known.
    var rewrite: FileRewrite?
    /// No file was there.
    var isGone = false
}

/// What a file row that undo writes back keeps of what is known of the file now.
struct KeptOfFile {
    var earlierPrints: [String]
    /// What a listen found, where it describes the file as it was just before the undo.
    var listen: FileListen?
    /// The row as it is now, where it is of the very file that is written back and that file
    /// was not mended by the operation: what is silence in it since stays so.
    var now: BookFile?
    /// For a file the operation mended: its row as it is now.
    var mended: BookFile?
}

/// What undoing an operation needs to know about where its moves put files, made once
/// for the whole operation: a batch can hold every file of the library.
final class UndoPaths {
    let moves: [MoveRecord]
    /// Whether any of the moves was a copy; most operations make none.
    private let hasCopies: Bool
    /// How many paths have been resolved on disk (`comparable`).
    private(set) var resolved = 0

    /// Where each move put its file, by that place, to where it came from: made once, the
    /// first time it is asked for, resolving each move's destination once.
    lazy var movedBack: [String: String] = byPlace.mapValues(\.from)

    private lazy var byPlace: [String: MoveRecord] = {
        var found: [String: MoveRecord] = [:]
        for move in moves { found[comparable(URL(fileURLWithPath: move.to))] = move }
        return found
    }()

    init(_ moves: [MoveRecord]) {
        self.moves = moves
        hasCopies = moves.contains(where: \.wasCopy)
    }

    /// Whether undo deletes the file at `url`: a copy, whose original is still there. (Where
    /// the original has gone, the copy takes its place.)
    func isCopyToDelete(_ url: URL) -> Bool {
        guard hasCopies, let move = byPlace[comparable(url)], move.wasCopy else { return false }
        return FileManager.default.fileExists(atPath: move.from)
    }

    func comparable(_ url: URL) -> String {
        resolved += 1
        return LibraryService.comparablePath(url)
    }
}

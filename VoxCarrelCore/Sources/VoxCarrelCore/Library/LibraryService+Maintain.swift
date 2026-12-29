import Foundation

extension LibraryService {
    // MARK: Roles

    /// Changes what a file is to its book (e.g. extra to ebook) and re-files it. Undoable.
    ///
    /// - Throws: `LibraryError.fileNotFound` for an unknown file id; `LibraryError.invalidRole`
    ///   when the format cannot have the role (audio formats are always audio; ebook formats
    ///   are an ebook or an extra); the organiser's error when the file cannot be moved, in
    ///   which case nothing has changed.
    public func setRole(_ role: FileRole, forFile fileId: Int64) throws {
        try refuseWhileLayoutChangeIsInterrupted()
        let work = try startWork()
        defer { withExtendedLifetime(work) {} }
        // M1
        guard let target = try store.file(id: fileId), let bookId = target.bookId,
              let book = try store.book(id: bookId)
        else { throw LibraryError.fileNotFound(fileId) }
        // A comic is only ever read: it is no book's extra.
        // And a file of a format this version does not know stays what it is.
        let allowed: Set<FileRole> =
            !target.format.isKnown ? [target.role]
            : target.format.defaultRole == .audio ? [.audio] : target.format.isComic ? [.ebook] : [.ebook, .extra]
        guard allowed.contains(role) else { throw LibraryError.invalidRole }
        guard role != target.role else { return }
        let pattern = try folderPattern()

        // M2: audio, then ebooks, then extras. Each group keeps its order, and the file
        // that changed joins the end of its new group.
        let rows = try store.files(bookId: bookId)
        var moved = target
        moved.role = role
        // A file that was filed as an extra before its name was recorded: the name it
        // has now is the one to give back if it becomes an extra again.
        if target.role == .extra, moved.originalName == nil {
            moved.originalName = store.url(for: target).lastPathComponent
        }
        let ordered = [FileRole.audio, .ebook, .extra].flatMap { wanted in
            rows.filter { $0.id != fileId && $0.role == wanted } + (wanted == role ? [moved] : [])
        }
        // Only the file that becomes an ebook is opened.
        var files = ordered.map { row in
            workingFile(
                at: store.url(for: row), format: row.format, role: row.role, existing: row,
                read: row.id == fileId && role != .extra)
        }
        guard let index = ordered.firstIndex(where: { $0.id == fileId }) else {
            throw LibraryError.fileNotFound(fileId)
        }
        if role == .extra {
            // An extra is never written, so it holds nothing and has no write to fail.
            files[index].holds = []
            files[index].writeProblem = nil
        }

        var operation = PendingOperation()
        let storedCoverBefore: String?
        do {
            storedCoverBefore = try saveStoredCoverForUndo(bookId: bookId, token: operation.token)
        } catch {
            removeUndoData(token: operation.token)
            throw error
        }

        // Re-filed as a save would (E3, E6); a book that is not filed stays where it is.
        // A file that becomes an extra again goes back under the name it first had there.
        var moves: [(index: Int, move: PlannedMove)] = []
        let sources = files.enumerated().map { offset, file in
            FilingSource(
                url: file.url, role: file.role,
                extraName: offset == index && role == .extra ? file.originalName : nil)
        }
        var folderPath = book.folderPath
        // FP41: a book that belongs in another book's folder is not moved there; it
        // stays where it is, its files as they are named, and is flagged.
        var folderTaken = false
        if book.folderPath != nil,
           let plan = filingPlan(
               for: sources, metadata: book.metadata, pattern: pattern, titleSuffix: book.editionSuffix) {
            var owners: FolderOwners?
            if !plan.moves.isEmpty, isAnotherBooksFolder(plan.folder, for: bookId, kind: BookKind(of: sources), owners: &owners) {
                folderTaken = true
            } else {
                moves = plan.moves
                // As a save (E3): the folder the files are moved into is the book's folder.
                if !moves.isEmpty { folderPath = store.storedPath(for: plan.folder) }
            }
        }
        let records: [MoveRecord]
        do {
            if !moves.isEmpty {
                // One file can be given the name another had, and nothing would then look missing.
                let parts = Self.partPositions(for: rows.map(\.role))
                let before = Dictionary(zip(rows.map(\.id), parts), uniquingKeysWith: { first, _ in first })
                try recordMoves(
                    of: bookId, files, moves: moves.map { ($0.index, $0.move.to) }, written: role == .extra ? [] : [index],
                    token: operation.token, states: ordered.map { (before[$0.id] ?? nil, nil) })
                operation.recordsMoves = true
            }
            try stopIfTakenOver()
            records = try organiser.transfer(moves.map(\.move), mode: .move, pruneRoot: layout.root)
        } catch {
            if !Self.leftFilesOut(error) {
                removeSaveRecord(operation.token)
                removeUndoData(token: operation.token)
            }
            throw error
        }
        for (index, move) in moves { files[index].url = move.to }

        if role != .extra {
            let parts = Self.partPositions(for: files.map(\.role))
            writeTags(
                book.metadata, cover: .keep, part: parts[index], to: &files[index],
                restorePart: parts[index], coverBefore: nil, token: operation.token)
        }

        var updated = book
        updated.folderPath = folderPath
        if folderTaken { updated.needsAttention = true }
        updated.appOnlyFields = keepingCoverMembership(
            of: book, in: Self.appOnlyFields(files: files, hasStoredCover: false))
        updated.genreTag = Self.genreTag(after: files, of: updated, recorded: book.genreTag)
        operation.add(
            .init(book: updated, files: bookFiles(files)),
            snapshot: BookSnapshot(
                bookId: bookId, bookBefore: book, filesBefore: rows,
                fileStates: files.compactMap(\.state), storedCoverBefore: storedCoverBefore),
            storedCover: .keep, records: records)
        _ = try commit(operation, label: "Change file role")
    }

    /// E9 for a write that keeps the cover: `.cover` stays app-only exactly when it was.
    func keepingCoverMembership(of book: Book, in fields: [MetadataField]) -> [MetadataField] {
        var fields = fields.filter { $0 != .cover }
        if book.appOnlyFields.contains(.cover) { fields.append(.cover) }
        return fields
    }

    // MARK: Read status

    /// Marks books unread, in progress or finished. Not part of undo.
    public func setReadStatus(_ status: ReadStatus, for bookIds: [Int64], on date: Date = Date()) throws {
        try store.setReadStatus(status, for: bookIds, on: date)  // M3
    }

    // MARK: Rewriting tags

    /// Writes each book's metadata, as the database has it, into all its audio and ebook
    /// files again (covers are left alone). For files whose tags could not be written
    /// earlier, or that another program has changed. Nothing is moved. Undoable.
    ///
    /// The outcome for a book lists what is now in the app only and the files that still
    /// could not be written; an unknown id gives `.failed`. A book for which nothing was
    /// written and nothing changed is reported as saved without being recorded.
    public func rewriteTags(for bookIds: [Int64]) throws -> [SaveOutcome] {
        try rewriteTags(for: bookIds, writing: { _ in true }) { count in
            count == 1 ? "Rewrite tags" : "Rewrite tags for \(count) books"
        }
    }

    /// As `rewriteTags(for:)`, for the files of each book that `writing` picks; the
    /// others are not opened to be written. `label` names the operation, given the
    /// number of books it recorded.
    func rewriteTags(
        for bookIds: [Int64], writing: (WorkingFile) -> Bool, label: (Int) -> String
    ) throws -> [SaveOutcome] {
        try refuseWhileLayoutChangeIsInterrupted()
        let work = try startWork()
        defer { withExtendedLifetime(work) {} }
        var operation = PendingOperation()
        var handled = Set<Int64>()

        enum Prepared {
            case failed(String)
            case done(appOnlyFields: [MetadataField], problems: [FileProblem])
        }
        let prepared = bookIds.map { bookId -> Prepared in
            guard handled.insert(bookId).inserted else {
                return .failed("That book is already being rewritten by this call")
            }
            let book: Book
            let rows: [BookFile]
            var files: [WorkingFile]
            let storedCoverBefore: String?
            do {
                guard let found = try store.book(id: bookId) else { throw LibraryError.bookNotFound(bookId) }
                book = found
                rows = try store.files(bookId: bookId)
                // A book with no files (owned elsewhere) has nothing to write and
                // nothing in the app only: it is as it should be.
                if rows.isEmpty { return .done(appOnlyFields: [], problems: []) }
                files = workingFiles(for: rows)
                storedCoverBefore = try saveStoredCoverForUndo(bookId: bookId, token: operation.token)
            } catch {
                handled.remove(bookId)
                return .failed(Self.reason(for: error))
            }

            let parts = Self.partPositions(for: files.map(\.role))
            for index in files.indices where writing(files[index]) {
                writeTags(
                    book.metadata, cover: .keep, part: parts[index], to: &files[index],
                    restorePart: parts[index], coverBefore: nil, token: operation.token)
            }
            var updated = book
            updated.appOnlyFields = keepingCoverMembership(
                of: book, in: Self.appOnlyFields(files: files, hasStoredCover: false))
            updated.durationSeconds = Self.remeasuredDuration(files, recorded: book.durationSeconds)
            updated.genreTag = Self.genreTag(after: files, of: updated, recorded: book.genreTag)
            let newRows = bookFiles(files)

            // Recorded only when a file was really changed or the database would be.
            let changed = files.contains { $0.state != nil }
                || updated.appOnlyFields != book.appOnlyFields
                || updated.durationSeconds != book.durationSeconds
                || updated.genreTag != book.genreTag
                || newRows.map(\.writeProblem) != rows.map(\.writeProblem)
                || newRows.map(\.lengthProblem) != rows.map(\.lengthProblem)
            if changed {
                operation.add(
                    .init(book: updated, files: newRows),
                    snapshot: BookSnapshot(
                        bookId: bookId, bookBefore: book, filesBefore: rows,
                        fileStates: files.compactMap(\.state), storedCoverBefore: storedCoverBefore),
                    storedCover: .keep, records: [])
            }
            return .done(appOnlyFields: updated.appOnlyFields, problems: Self.fileProblems(files))
        }

        let count = operation.writes.count
        if count > 0 {
            _ = try commit(operation, label: label(count))
        } else {
            removeUndoData(token: operation.token)
        }
        return zip(bookIds, prepared).map { bookId, result in
            switch result {
            case .failed(let reason):
                return .failed(bookId: bookId, reason: reason)
            case .done(let fields, let problems):
                return .saved(bookId: bookId, refiled: false, appOnlyFields: Set(fields), fileProblems: problems)
            }
        }
    }

    // MARK: Removing a book

    /// Removes a book from the library. Its files go to the Trash, or stay where they are.
    /// A book with no files (owned elsewhere) is simply removed, with its stored cover:
    /// there is nothing to send to the Trash, whatever `moveFilesToTrash` says.
    ///
    /// Not undoable through VoxCarrel: use the Finder's Put Back. If the last recorded
    /// operation involved this book, it can no longer be undone and is forgotten.
    ///
    /// - Throws: `LibraryError.bookNotFound` for an unknown id. If a file cannot be moved
    ///   to the Trash, that error: the book then stays in the database, and files already
    ///   in the Trash stay there.
    public func removeBook(id: Int64, moveFilesToTrash: Bool) throws {
        try refuseWhileLayoutChangeIsInterrupted()
        let work = try startWork()
        defer { withExtendedLifetime(work) {} }
        guard let leaving = try store.book(id: id) else { throw LibraryError.bookNotFound(id) }
        let urls = try store.files(bookId: id).map { store.url(for: $0) }
        // The book's details file goes with it, when the folder is the book's alone.
        var detailsFolder: URL?
        if let path = leaving.folderPath, let owners = try? folderOwners(ofFoldersOf: [leaving]), let key = owners.folder(of: id),
           !key.isEmpty, !owners.isUsed(key, byOtherThan: id) {
            detailsFolder = store.url(forFolder: path)
        }

        if moveFilesToTrash {
            let fm = FileManager.default
            // One that is not there is no hindrance; one that cannot be looked at now would stay
            // behind with nothing in the library to say whose it is.
            for url in urls where !fm.fileExists(atPath: url.path) && !isTrulyMissing(url) {
                throw LibraryError.filesNotReachable(url.lastPathComponent)
            }
            for url in urls where fm.fileExists(atPath: url.path) {
                try trashItem(url)  // M5: stops here, before the database is touched
            }
            for url in urls {
                removeEmptyFolders(from: url.deletingLastPathComponent())
            }
        }

        // M4: an undo that involves this book could no longer be honoured.
        var change = LibraryChange()
        change.deletedBookIds = [id]
        change.cutsJournalThrough = try newestBatchInvolving(bookId: id, files: urls)
        try beforeCommit?()
        try store.apply(change)

        try? covers.remove(for: id)
        if change.cutsJournalThrough != nil { forgetUndoData() }
        if let detailsFolder {
            for name in [DetailsFile.fileName, DetailsFile.audiobookFileName] {
                let file = detailsFolder.appendingPathComponent(name, isDirectory: false)
                if DetailsFile.isOurs(at: file) { try? FileManager.default.removeItem(at: file) }
            }
            removeEmptyFolders(from: detailsFolder)
        }
    }

    /// The newest recorded batch that changed this book or moved one of its files; nil
    /// when none did. An operation that cannot itself be undone, done to such a book,
    /// leaves that batch unsafe to undo, and with it every earlier one, since a batch
    /// is undone only after those that came after it: the journal is cut through it.
    /// Later batches, which are about other books, stay. A batch whose undo data cannot
    /// be read says nothing about which books it changed (and can never be undone, see
    /// `undoLast`): only its moves are looked at.
    ///
    /// Asked once for each book that is removed, so the journal is not read through each
    /// time: what each batch involves is indexed once (`JournalIndex`) and kept while
    /// the journal holds the same batches.
    func newestBatchInvolving(bookId: Int64, files: [URL]) throws -> Int64? {
        let stamps = try store.batchStamps()
        guard !stamps.isEmpty else { return nil }
        let index: JournalIndex
        if let kept = keptJournalIndex, kept.stamps == stamps {
            index = kept
        } else {
            index = JournalIndex(stamps: stamps, batches: try store.batches())
            keptJournalIndex = index
        }
        let paths = Set(files.map { Self.comparablePath($0) })
        let names = Set(files.flatMap { [JournalIndex.name($0.path), JournalIndex.name(Self.comparablePath($0))] })
        var moved: Set<Int64> = []
        for name in names {
            for (batch, path) in index.movesByName[name] ?? [] where !moved.contains(batch) {
                if paths.contains(Self.comparablePath(URL(fileURLWithPath: path))) { moved.insert(batch) }
            }
        }
        return stamps.first { index.books[$0.id]?.contains(bookId) == true || moved.contains($0.id) }?.id
    }

    /// Whether the batch Undo would reverse next involves this book.
    func lastBatchInvolves(bookId: Int64, files: [URL]) throws -> Bool {
        guard let last = try store.lastBatch() else { return false }
        return Self.batch(last, involves: bookId, files: files)
    }

    private static func batch(_ batch: OperationBatch, involves bookId: Int64, files: [URL]) -> Bool {
        if let data = batch.snapshot, let snapshot = OperationSnapshot.usable(from: data),
           snapshot.books.contains(where: { $0.bookId == bookId })
            || snapshot.layoutChange?.books.contains(where: { $0.bookId == bookId }) == true
            || snapshot.merge?.removed.contains(where: { $0.book.id == bookId }) == true {
            return true
        }
        let paths = Set(files.map { Self.comparablePath($0) })
        return batch.moves.contains { move in
            [move.from, move.to].contains { paths.contains(Self.comparablePath(URL(fileURLWithPath: $0))) }
        }
    }

    /// Removes `folder` if it is empty (ignoring .DS_Store and a details file written here), then its parents, stopping at
    /// the first folder that is not empty. Only folders strictly inside the library.
    func removeEmptyFolders(from folder: URL) {
        let fm = FileManager.default
        let rootPrefix = layout.root.standardizedFileURL.path + "/"
        var current = folder.standardizedFileURL
        while current.path.hasPrefix(rootPrefix) {
            guard let contents = try? fm.contentsOfDirectory(atPath: current.path),
                  DetailsFile.holdsNothingElse(contents, in: current),
                  (try? fm.removeItem(at: current)) != nil
            else { return }
            current = current.deletingLastPathComponent()
        }
    }

    // MARK: The launch check

    /// Puts right books whose description is only a shop's mark. An earlier version read
    /// the comment Libro.fm writes into its files ("<author> Purchased from Libro.fm.")
    /// as the book's description. Such a description is cleared, and a book with audio
    /// is marked as bought from that shop unless it already says so.
    ///
    /// Only the catalogue changes, and each change is in the book's history. The files
    /// keep the shop's comment; a description tag holding the same words is passed over
    /// when the file is read, and goes the next time the book's details are written.
    /// A book put right is not found again, so a second call changes nothing.
    /// - Returns: How many books were changed.
    func clearShopNotes(in books: inout [Book], files: [Int64?: [BookFile]]) throws -> Int {
        var cleared = 0
        for index in books.indices {
            guard let id = books[index].id, let shop = AudioTagIO.shopMark(inComment: books[index].summary) else { continue }
            let hasAudio = (files[id] ?? []).contains { $0.role == .audio }
            books[index] = try store.modifyBook(id: id) { book, _ in
                book.summary = nil
                if hasAudio { Self.give(ExternalCopy(kind: shop, form: .audio, holding: .purchased), to: &book) }
            }
            cleared += 1
        }
        return cleared
    }

    /// Checks the library folder against the database. Run at launch.
    ///
    /// First of all a change of folder layout that was cut short is put right
    /// (`recoverInterruptedLayoutChange`): `recoveredLayoutChange` and
    /// `layoutChangeProblem` say what came of that. Then a merge of entries that was
    /// cut short is put right (`recoverInterruptedMerge`): `recoveredMerge` and
    /// `mergeProblem`. Then the same for a mend of audio files (`recoverInterruptedMend`):
    /// `recoveredMend`, `mendFilesLeft` and `mendProblem`. And for an order of parts
    /// (`recoverInterruptedPartsOrder`): `partsOrderPutBack` and `partsOrderProblem`.
    ///
    /// Looks only at names, sizes and whether files exist. No file is opened, except for
    /// what `checkLengths` does: the audio files of a book whose recorded length cannot
    /// be right for their size, or one of whose files is recorded as stating the wrong
    /// length, are read; and once in the life of a library, a few small reads are made
    /// of every MP3 to look at its length header; and where a re-encode left a file as it
    /// was beside the new one, a few bytes of it are read for its length, and the sound of
    /// both only when it is the file the catalogue knows (`recordInterruptedReencodes`); and
    /// what putting parts back needs.
    /// Records nothing in the journal, and
    /// changes no file other than deleting working copies left by an interrupted tag
    /// write or mend (one of BookMend's is read through first, with the files beside it),
    /// and the empty remains of the place where a change of folder layout sets
    /// folders aside. Symbolic links are not followed, and packages and hidden folders
    /// are not looked inside; but a book folder left set aside by an interrupted change
    /// of folder layout, or left under a half-moved name, is reported
    /// (`strandedFolders`) and never touched.
    ///
    /// Throws `LibraryError.booksNotReachable` while the books' folder cannot be
    /// reached: a drive that is away is not a library whose files have gone, and no
    /// book is ever flagged for it.
    public func reconcile() throws -> ReconcileReport {
        if !store.booksAreReachable { throw LibraryError.booksNotReachable }
        var report = ReconcileReport()
        // What another Mac is in the middle of is not something that was cut short.
        let work = holdLibrary()
        defer { withExtendedLifetime(work) {} }
        if let mac = otherMacAtWork() {
            report.inUseBy = mac
            return report
        }
        let fm = FileManager.default

        // FP43: a change of folder layout that was cut short is put right before
        // anything is checked, so that what is checked is the library as it should be.
        let recovery = try recoverInterruptedLayoutChange()
        report.recoveredLayoutChange = recovery.foldersPutBack
        report.layoutChangeProblem = recovery.problem
        report.strandedFolders = recovery.unresolved
        // While that could not be done the folders are known not to be where the
        // catalogue says: checking them against it would only flag every book the
        // change had moved. The check waits until the library has been put right.
        if recovery.problem != nil { return report }
        // The same for a merge of entries that was cut short.
        let merge = try recoverInterruptedMerge()
        report.recoveredMerge = merge.filesPutBack
        report.mergeProblem = merge.problem
        report.mergeFilesOutOfPlace = merge.unresolved
        if merge.problem != nil { return report }
        // And for a mend of audio files.
        let mend = try recoverInterruptedMend()
        report.recoveredMend = mend.filesPutBack
        report.mendFilesLeft = mend.filesLeft
        report.mendProblem = mend.problem
        report.mendFilesOutOfReach = mend.unresolved
        report.removedWorkingCopies = mend.removedCopies
        report.mendCopiesTrashed = mend.copiesTrashed
        report.mendCopies = mend.copiesLeft
        if mend.problem != nil { return report }
        // And for an order of parts.
        let order = try recoverInterruptedPartsOrder()
        report.partsOrderPutBack = order.putBack
        report.partsOrderProblem = order.problem
        report.partsOrderFiles = order.unresolved
        if order.problem != nil { return report }
        // Saves and an Undo that were cut short. Neither stops what follows.
        let saves = try recoverInterruptedSaves(tells: true)
        report.savePutBack = saves.putBack + savesPutBackUntold
        savesPutBackUntold = 0
        report.saveWaiting = saves.waiting
        report.saveUnsure = saves.unsure
        do {
            report.undoFinished = try finishInterruptedUndo()
        } catch {
            report.undoProblem = Self.describe(error)
            if case LibraryError.undoCutShort(_, canTryAgain: false) = error {} else {
                report.undoCanTryAgain = try store.lastBatch() != nil
            }
        }

        // R1, R2
        let pattern = try folderPattern()
        var books = try store.books()
        let rowsByBook = Dictionary(grouping: try store.allFiles(), by: \.bookId)
        // A shop's mark once taken for a description. Only the catalogue is changed.
        report.shopNotesCleared = try clearShopNotes(in: &books, files: rowsByBook)
        var tracked = Set<String>()
        // Every file of the library is compared by its path, and following links for
        // each one asks the file system a question a file. Inside the library the
        // folder's own links are followed once, and the rest of a path is taken as it
        // is written: the walk below goes through no link, so what it finds is spelled
        // as the catalogue spells it. Any other path is worked out the long way.
        let rootResolved = Self.comparablePath(layout.root)
        let rootSpellings = Set([layout.root.standardizedFileURL.path, layout.root.resolvingSymlinksInPath().standardizedFileURL.path])
            .map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        func comparable(_ url: URL) -> String {
            let path = url.standardizedFileURL.path
            for spelling in rootSpellings where path.hasPrefix(spelling) {
                return rootResolved + "/" + path.dropFirst(spelling.count).lowercased()
            }
            // A file on a drive that does not answer is taken as it is written: working
            // out its links would wait on the drive for every file there.
            guard DriveProbe.shared.answers(url) else { return path.lowercased() }
            return Self.comparablePath(url)
        }
        var recovered: [Int64] = []
        var newlyFlagged: [Int64] = []
        var owners: FolderOwners?
        for book in books.sorted(by: { ($0.id ?? 0) < ($1.id ?? 0) }) {
            guard let id = book.id else { continue }
            ReconcileSeam.beforeBook?()
            let rows = rowsByBook[id] ?? []
            for row in rows { tracked.insert(comparable(store.url(for: row))) }
            switch fileCheck(of: book, files: rows, pattern: pattern, owners: &owners) {
            case .missing(let newly):
                // A drive that went while the check was under way is not a library whose
                // files have gone: nothing found is kept, and no book is flagged.
                if !store.booksAreReachable { throw LibraryError.booksNotReachable }
                report.booksWithMissingFiles.append(id)
                if newly { newlyFlagged.append(id) }
            case .recovered:
                recovered.append(id)
            case .asItWas:
                break
            }
        }
        report.booksRecovered = recovered
        if !newlyFlagged.isEmpty, !store.booksAreReachable { throw LibraryError.booksNotReachable }
        if !newlyFlagged.isEmpty || !recovered.isEmpty {  // R6: otherwise nothing is written
            try store.setNeedsAttention(flagging: newlyFlagged, clearing: recovered)
        }

        // R7: lengths recorded from MP3 headers that state the wrong length. R8: once for
        // a library, and for a book whose files have come back, every MP3's header is
        // looked at. The library is only noted as looked over once every book has been,
        // so a check that was cut short is simply made again.
        let lookedOver = try store.note(Self.lengthHeadersNote) != nil
        for book in books {
            guard let id = book.id, !report.booksWithMissingFiles.contains(id) else { continue }
            let found = try checkLengths(
                of: book, files: rowsByBook[id] ?? [], lookingAtHeaders: !lookedOver || recovered.contains(id))
            if found.corrected { report.correctedLengths += 1 }
            report.filesWithWrongLength += found.newlyWrong
            if found.waitsForFiles { report.booksKeptElsewhere += 1 }
        }
        // Not noted as looked over while some books could not be: they are looked at
        // when their files are on this Mac.
        if !lookedOver, report.booksKeptElsewhere == 0 { try store.setNote(Self.lengthHeadersNote, to: "1") }

        // Edition kinds recorded under an older rule, and parts once thought missing.
        try recheckEditions(books: try store.books(), files: rowsByBook)

        // R3, R4: one pass over the folder, by name only.
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isRegularFileKey, .isHiddenKey]
        guard let walker = fm.enumerator(at: layout.root, includingPropertiesForKeys: keys, options: []) else {
            return report
        }
        let keptRoot = layout.root.standardizedFileURL.path
        // Their names are theirs alone.
        let toldCopies = Set(report.mendCopies.map(\.lastPathComponent))
        var copies: [URL] = []
        var missingKinds = Set<String>()
        for row in report.booksWithMissingFiles.flatMap({ rowsByBook[$0] ?? [] }) {
            let url = store.url(for: row)
            if !fm.fileExists(atPath: url.path) { missingKinds.insert(Self.kindInFolder(comparable(url))) }
        }
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let name = url.lastPathComponent
            let hidden = name.hasPrefix(".") || values.isHidden == true
            if values.isSymbolicLink == true {
                walker.skipDescendants()
                continue
            }
            if values.isDirectory == true {
                // As the scanner: hidden folders, packages and folders named like a book
                // file are not looked inside.
                if hidden || values.isPackage == true || FileFormat(url: url) != nil {
                    walker.skipDescendants()
                }
                // Files kept when a book stopped using them are nobody's, and meant to be.
                if name == Self.keptFilesFolderName, url.deletingLastPathComponent().standardizedFileURL.path == keptRoot {
                    walker.skipDescendants()
                    continue
                }
                // A folder under a half-moved name is said, not passed over in silence.
                if Self.isStrandedMove(name) { report.strandedFolders.append(StrandedFolder(url: url)) }
                continue
            }
            guard values.isRegularFile == true else { continue }
            if hidden {
                if Self.isStrandedMove(name) {
                    report.strandedFiles.append(url)
                } else if Self.isBookMendCopy(name) {
                    // It can be the only copy of a file, which could not be given its name.
                    guard isLeftBehind(url) else { continue }
                    if isHeldBeside(url), (try? fm.removeItem(at: url)) != nil {
                        report.removedWorkingCopies += 1
                        report.mendCopies.removeAll { $0.lastPathComponent == name }
                    } else if !toldCopies.contains(name) {
                        copies.append(url)
                    }
                } else if Self.isBookMendWriterFile(name) {
                    if isLeftBehind(url) { copies.append(url) }
                } else if Self.isWorkingCopy(name) {
                    // Beside a book's file of its kind that is missing, it may be all that is
                    // left of it: a write that broke off as the two changed places.
                    if missingKinds.contains(Self.kindInFolder(comparable(url))) {
                        report.strandedFiles.append(url)
                    } else if (try? fm.removeItem(at: url)) != nil {
                        report.removedWorkingCopies += 1
                    }
                }
            } else if FileFormat(url: url) != nil, !tracked.contains(comparable(url)) {
                if BookScanner.isKeptOriginal(name) {
                    report.reencodeOriginals.append(url)
                } else {
                    report.untrackedFiles.append(url)
                }
            }
        }
        let sorted = sortCopies(copies, files: rowsByBook.values.flatMap { $0 }, comparable: comparable)
        report.mendCopies += sorted.needed
        report.mendCopiesNotNeeded = sorted.notNeeded.sorted { $0.path < $1.path }
        // A re-encode that was cut short left the file as it was beside the new one.
        report.reencodesRecorded = try recordInterruptedReencodes(
            report.reencodeOriginals, files: rowsByBook, comparable: comparable)
        report.reencodeOriginals.sort { $0.path < $1.path }
        report.untrackedFiles.sort { $0.path < $1.path }
        report.strandedFiles.sort { $0.path < $1.path }
        report.mendCopies.sort { $0.path < $1.path }
        report.strandedFolders += foldersLeftSetAside()
        report.strandedFolders.sort { $0.url.path < $1.url.path }
        // Last, each book's details file is brought into line with the catalogue.
        refreshDetailsFiles()
        return report
    }

    /// Book folders left in the place where a change of folder layout sets folders
    /// aside for a moment (`LibraryLayout.movingFolder`): the change was interrupted
    /// there, or could not put them back. Each is reported with where it belongs, when
    /// the list kept beside it says. They are never moved or deleted here. What is left
    /// of an operation that has no folder set aside any more is cleared away.
    private func foldersLeftSetAside() -> [StrandedFolder] {
        let fm = FileManager.default
        var found: [StrandedFolder] = []
        let parking = layout.movingFolder
        for operation in ((try? fm.contentsOfDirectory(atPath: parking.path)) ?? []).sorted() {
            let folder = parking.appendingPathComponent(operation, isDirectory: true)
            guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { continue }
            let listURL = folder.appendingPathComponent(FolderMover.manifestName)
            let list = (try? Data(contentsOf: listURL))
                .flatMap { try? JSONDecoder().decode([FolderMover.ManifestEntry].self, from: $0) } ?? []
            let others = names.filter { $0 != FolderMover.manifestName }
            if others.isEmpty {
                // Only the list, and then only a folder that is empty, is removed.
                try? fm.removeItem(at: listURL)
                _ = rmdir(folder.path)
                continue
            }
            for name in others.sorted() {
                let entry = list.first { $0.parkedAs == name }
                found.append(
                    StrandedFolder(
                        url: folder.appendingPathComponent(name, isDirectory: true), belongsAt: entry?.folder,
                        wasMovingTo: entry?.movingTo))
            }
        }
        _ = rmdir(parking.path)
        return found
    }

    /// The note a library carries once the header of every MP3 in it has been looked at.
    static let lengthHeadersNote = "lengthHeadersChecked"

    /// What `checkLengths` did for one book.
    struct LengthCheck: Equatable {
        /// The book's recorded length was changed.
        var corrected = false
        /// Files that were not recorded as stating the wrong length, and now are.
        var newlyWrong = 0
        /// The book was not looked at, because a file of its audio is kept elsewhere
        /// and not on this Mac: looking would have fetched it.
        var waitsForFiles = false
    }

    /// R7 for one book: as `checkLengths` without looking at headers.
    /// - Returns: Whether the book's recorded length was changed.
    func correctLength(of book: Book, files rows: [BookFile]) throws -> Bool {
        try checkLengths(of: book, files: rows, lookingAtHeaders: false).corrected
    }

    /// R7 and R8 for one book that has MP3s. Its audio files are measured (read, and
    /// their frames counted where the header calls for it) when one of these holds:
    /// - the length recorded for the book cannot be right for the size of its audio files;
    /// - one of its files is recorded as stating the wrong length (the total may then
    ///   have been recorded before that was known);
    /// - `lookingAtHeaders`, and the length header of one of its MP3s is suspect:
    ///   implausible for the file's size, or at odds with the bitrate of the frames
    ///   sampled across the file (`MP3Length.needsScan`). This look costs a few small
    ///   reads a file and does not use the tag library.
    ///
    /// What is found wrong with each file's header is recorded, and the book's length is
    /// changed only when one of the files does state a wrong length: a length recorded
    /// by hand, or for files since replaced, is not this check's to change.
    ///
    /// The first two are judged from the database and file sizes alone, so a book with
    /// nothing wrong costs one `stat` a file. Not every file is opened when the book is
    /// measured: a file recorded as stating the wrong length counts for the length
    /// recorded as measured, unless the book's length is implausible; and a file that
    /// could not be measured before, and has not changed since, counts for the length
    /// it states. A book that is picked and has nothing wrong after all (a short file
    /// with a large picture in it) is read once: each of its files is recorded as
    /// measured and right (`BookFile.lengthMeasured`), with its size and date, and
    /// counts for that length at later launches for as long as it stays as it is. A
    /// file that has changed since is read again. Nothing is recorded in the journal
    /// and the book is not flagged.
    func checkLengths(of book: Book, files rows: [BookFile], lookingAtHeaders: Bool) throws -> LengthCheck {
        let audio = rows.filter { $0.role == .audio }
        guard let id = book.id, audio.contains(where: { $0.format == .mp3 }) else { return LengthCheck() }
        var bytes: UInt64 = 0
        // Nothing here opens a file that is not on this Mac: the book waits until it is.
        if audio.contains(where: { isKeptElsewhere(store.url(for: $0)) }) { return LengthCheck(waitsForFiles: true) }
        for row in audio {
            guard let stamp = QuickFileStamp(of: store.url(for: row)) else { return LengthCheck() }
            bytes += UInt64(max(0, stamp.size))
        }
        let recorded = book.durationSeconds ?? 0
        let implausible = recorded > 0 && !MP3Length.isPlausible(seconds: recorded, audioBytes: bytes)
        let knownWrong = audio.contains { $0.lengthProblem != nil }
        guard implausible || knownWrong || (lookingAtHeaders && hasSuspectHeader(audio)) else { return LengthCheck() }

        // As when files are added (A5): a sum over some of the parts would be wrong.
        var total = 0.0
        var anyWrong = false
        var found = LengthCheck()
        var problems: [Int64: LengthProblem?] = [:]
        var unmeasured: [Int64: UnmeasuredLength?] = [:]
        var measured: [Int64: MeasuredLength?] = [:]
        for row in audio {
            let url = store.url(for: row)
            if !implausible, let problem = row.lengthProblem {
                total += problem.trueSeconds
                anyWrong = true
                continue
            }
            if let state = row.lengthUnmeasured, state.describes(fileAt: url) {
                total += state.statedSeconds
                continue
            }
            // Read through before, found right, and not changed since.
            if row.lengthProblem == nil, let state = row.lengthMeasured, state.describes(fileAt: url) {
                total += state.seconds
                continue
            }
            willMeasure?(url)
            guard let fileId = row.id, let contents = try? metadataIO.read(url),
                  let seconds = contents.metadata.durationSeconds
            else { return LengthCheck() }
            total += seconds
            if contents.lengthProblem != nil { anyWrong = true }
            if contents.lengthProblem != row.lengthProblem {
                problems[fileId] = contents.lengthProblem
                if row.lengthProblem == nil { found.newlyWrong += 1 }
            }
            let state = contents.lengthCouldNotBeMeasured
                ? UnmeasuredLength(fileAt: url, statedSeconds: seconds) : nil
            if state != row.lengthUnmeasured { unmeasured[fileId] = state }
            // Right as it stands: remembered, so that it is not read through again.
            let right = contents.lengthProblem == nil && !contents.lengthCouldNotBeMeasured
                ? MeasuredLength(fileAt: url, seconds: seconds) : nil
            if right != row.lengthMeasured { measured[fileId] = right }
        }
        found.corrected = anyWrong && abs(total - recorded) > 0.5
        guard found.corrected || !problems.isEmpty || !unmeasured.isEmpty || !measured.isEmpty else { return LengthCheck() }
        try store.setMeasuredLength(
            bookId: id, durationSeconds: found.corrected ? total : nil, lengthProblems: problems,
            unmeasured: unmeasured, measured: measured)
        // Remembering that a file is right is no finding.
        guard found.corrected || !problems.isEmpty || !unmeasured.isEmpty else { return LengthCheck() }
        return found
    }

    /// Whether the length header of one of these MP3s is suspect, from a few small reads
    /// of each. Files already known to state the wrong length, and files that could not
    /// be measured and have not changed, are not opened.
    private func hasSuspectHeader(_ audio: [BookFile]) -> Bool {
        audio.contains { row in
            guard row.format == .mp3, row.lengthProblem == nil else { return false }
            let url = store.url(for: row)
            if let state = row.lengthUnmeasured, state.describes(fileAt: url) { return false }
            if let state = row.lengthMeasured, state.describes(fileAt: url) { return false }
            let onRead = didReadHeader.map { seam in { (bytes: Int) in seam(url, bytes) } }
            guard let opening = try? MP3FrameScan.open(url, onRead: onRead) else { return false }
            return MP3Length.needsScan(statedSeconds: nil, opening: opening)
        }
    }

    /// What the launch check finds for one book.
    enum FileCheck: Equatable {
        /// At least one file is missing. `newlyFlagged` when the book was not flagged yet.
        case missing(newlyFlagged: Bool)
        /// Every file is present and the book was flagged only because one was missing:
        /// the flag can be cleared.
        case recovered
        /// Every file is present, and the flag (set or not) stays as it is.
        case asItWas
    }

    /// R1, R2 for one book, by whether its files exist: none is opened.
    ///
    /// A flagged book counts as flagged only for missing files when it is filed and can
    /// still be filed under the library's folder pattern; one that was never filed, or
    /// no longer can be, stays flagged.
    ///
    /// A book with no files (owned elsewhere) has none to miss and none to come back: it
    /// is never reported missing, flagged or recovered, and a flag it has stays.
    /// - Parameters:
    ///   - rows: The book's files, as recorded.
    ///   - pattern: The library's folder pattern, when the caller has it already. If it
    ///     has to be read here and cannot be, a flag is left as it is.
    ///   - owners: Which book has which folder, read when first needed: a caller that
    ///     checks many books passes the same one each time.
    func fileCheck(
        of book: Book, files rows: [BookFile], pattern: FolderPattern? = nil, owners: inout FolderOwners?
    ) -> FileCheck {
        guard !rows.isEmpty else { return .asItWas }
        // A book kept where its files are may be on a drive that is away: it is never
        // flagged for files that cannot be seen, and is not filed, so never "recovered".
        if book.keptOutside { return .asItWas }
        let fm = FileManager.default
        if rows.contains(where: { !fm.fileExists(atPath: store.url(for: $0).path) }) {
            return .missing(newlyFlagged: !book.needsAttention)
        }
        if book.needsAttention, book.folderPath != nil, let pattern = pattern ?? (try? folderPattern()),
           let folder = bookFolder(
               for: book.metadata, kind: BookKind(of: rows), pattern: pattern,
               titleSuffix: book.editionSuffix),
           // FP41: still flagged while the folder it belongs in is another book's.
           !isAnotherBooksFolder(folder, for: book.id, kind: BookKind(of: rows), owners: &owners) {
            return .recovered
        }
        return .asItWas
    }

    func fileCheck(of book: Book, files rows: [BookFile], pattern: FolderPattern? = nil) -> FileCheck {
        var owners: FolderOwners?
        return fileCheck(of: book, files: rows, pattern: pattern, owners: &owners)
    }

    private static let uuidPattern = "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"

    /// `.voxcarrel-<UUID>.<ext>`: the working copy of a tag write (`SafeFileUpdate`); or one
    /// of BookMend's (`isBookMendCopy`).
    static func isWorkingCopy(_ name: String) -> Bool {
        name.range(of: "^\\.voxcarrel-\(uuidPattern)\\.[A-Za-z0-9]+$", options: .regularExpression) != nil
            || isBookMendCopy(name)
    }

    /// `.bookmend-<UUID>.<ext>`: the working copy of a mend, with `.rebuild` after it for the
    /// one an undo writes beside that. The bookmend command and BookMend for Mac make them
    /// too, and may be at work on the same files: one is cleared only once `isLeftBehind`,
    /// and only where nothing is lost with it (`isHeldBeside`). One of a mend of
    /// VoxCarrel's that was cut short goes as that is put right (`clearCopies`).
    static func isBookMendCopy(_ name: String) -> Bool {
        name.range(of: "^\\.bookmend-\(uuidPattern)\\.[A-Za-z0-9]+(\\.rebuild)?$", options: .regularExpression) != nil
    }

    /// `.bookmend-<UUID>.<ext>.sb-…`: what the system's writer works in beside such a copy
    /// while a file is re-encoded. One stays when that is killed.
    static func isBookMendWriterFile(_ name: String) -> Bool {
        name.range(
            of: "^\\.bookmend-\(uuidPattern)\\.[A-Za-z0-9]+\\.sb-[A-Za-z0-9]+-[A-Za-z0-9]+$", options: .regularExpression) != nil
    }

    /// The type of the audio file a working copy of BookMend's was made from, or the system
    /// writer's file beside such a copy.
    private static func typeOfCopy(_ name: String) -> String {
        // `.bookmend-<UUID>`, the type, and what comes after it.
        let parts = name.split(separator: ".")
        return parts.count > 1 ? parts[1].lowercased() : ""
    }

    /// Tells the working copies that may be the only copy of a file from those that are not
    /// needed: the file they were made from keeps its name until the new one takes it, so
    /// where every audio file of their type that the catalogue has in their folder is at its
    /// name, none was lost. The system writer's files count only in such a folder: elsewhere
    /// they are some other program's.
    private func sortCopies(
        _ copies: [URL], files rows: [BookFile], comparable: (URL) -> String
    ) -> (needed: [URL], notNeeded: [URL]) {
        guard !copies.isEmpty else { return ([], []) }
        func folder(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        let folders = Set(copies.map { folder(comparable($0)) })
        /// By folder and type, whether every file is at its name.
        var whole: [String: Bool] = [:]
        for row in rows where row.role == .audio && row.bookId != nil {
            let url = store.url(for: row), place = folder(comparable(url))
            guard folders.contains(place) else { continue }
            let key = place + "/" + url.pathExtension.lowercased()
            if whole[key] != false { whole[key] = Self.isFile(at: url) }
        }
        var needed: [URL] = [], notNeeded: [URL] = []
        for copy in copies {
            let name = copy.lastPathComponent
            switch whole[folder(comparable(copy)) + "/" + Self.typeOfCopy(name)] {
            case true?: notNeeded.append(copy)
            case false?: needed.append(copy)
            case nil: if !Self.isBookMendWriterFile(name) { needed.append(copy) }
            }
        }
        return (needed, notNeeded)
    }

    /// Whether a working copy of BookMend's holds nothing that a file beside it does not:
    /// it is empty, all of it is how that file begins (a copy cut off while it was made), or
    /// its sound is that file's, to the last byte. Nothing is said of one that cannot be read.
    private func isHeldBeside(_ copy: URL) -> Bool {
        guard let size = QuickFileStamp(of: copy)?.size else { return false }
        if size == 0 { return true }
        let named = copy.pathExtension == "rebuild" ? copy.deletingPathExtension() : copy
        let folder = copy.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.contains { name in
            let file = folder.appendingPathComponent(name)
            guard !name.hasPrefix("."), file.pathExtension.lowercased() == named.pathExtension.lowercased(),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            else { return false }
            return (try? ContentPrint.holdsAll(of: copy, in: file)) ?? false
        }
    }

    /// Whether nothing has been done to a working copy for over a day. A copy can have the
    /// date of the file it was made from, so the latest of its dates counts, which is when
    /// it was made where the disk keeps that.
    private func isLeftBehind(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        let latest = max(info.st_mtimespec.tv_sec, info.st_ctimespec.tv_sec, info.st_birthtimespec.tv_sec)
        return today().timeIntervalSince1970 - Double(latest) > 86400
    }

    /// A file's folder and its ending, from its path as it is compared.
    static func kindInFolder(_ path: String) -> String {
        (path as NSString).deletingLastPathComponent + "/*." + (path as NSString).pathExtension.lowercased()
    }

    /// `.voxcarrel-moving-<UUID>`: a real file parked mid-move by the organiser.
    static func isStrandedMove(_ name: String) -> Bool {
        name.range(of: "^\\.voxcarrel-moving-\(uuidPattern)$", options: .regularExpression) != nil
    }
}

/// A test's way in to the launch check: called before each book is looked at.
enum ReconcileSeam {
    @TaskLocal static var beforeBook: (@Sendable () -> Void)?
}

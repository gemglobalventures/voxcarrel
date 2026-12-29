import Foundation

extension LibraryService {
    /// Saves one or more edits as a single undoable operation.
    ///
    /// Edits are handled in order and independently: one that cannot be saved gets
    /// `.failed` and its book is left exactly as it was. An edit that changes nothing is
    /// reported as saved without being written. Throws only when the library's folder
    /// pattern cannot be read, before anything is done, or when the database commit
    /// fails, in which case everything the call did is reversed.
    public func save(_ edits: [BookEdit]) throws -> [SaveOutcome] {
        try save(edits) { count, title in
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return count == 1 ? "Edit \(name.isEmpty ? "book" : name)" : "Edit \(count) books"
        }
    }

    /// As `save(_:)`, recorded under this name: what Undo says it would undo.
    public func save(_ edits: [BookEdit], named name: String) throws -> [SaveOutcome] {
        try save(edits) { _, _ in name }
    }

    /// As `save(_:named:)` for a rename: the shelves whose rules say the old name follow
    /// it, in the same operation. When some book could not be given the new one, those
    /// that leave the old name out leave out both.
    func save(_ edits: [BookEdit], named name: String, following rename: ShelfRename) throws -> [SaveOutcome] {
        try save(edits, following: rename) { _, _ in name }
    }

    /// As `save(_:)`, recorded under the name `label` gives it: from the number of
    /// books written and the title of the last of them.
    ///
    /// While the folder the books are in cannot be reached the edits are held
    /// (`saveHeld`): the catalogue changes now, and the files when the drive is back.
    func save(
        _ edits: [BookEdit], following rename: ShelfRename? = nil, label: (_ count: Int, _ title: String) -> String
    ) throws -> [SaveOutcome] {
        func rules(_ allSaved: Bool) throws -> [ShelfRuleChange] {
            guard let rename else { return [] }
            return try store.shelfRules(following: [rename], someKeepTheOldName: !allSaved)
        }
        if !store.booksAreReachable {
            let outcomes = try saveHeld(edits)
            let saved = outcomes.filter { if case .saved = $0 { true } else { false } }.count
            if saved > 0 { try store.write(rules(saved == outcomes.count)) }
            return outcomes
        }
        try refuseWhileLayoutChangeIsInterrupted()
        let work = try startWork()
        defer { withExtendedLifetime(work) {} }
        let askedCount = edits.count
        let pattern = try folderPattern()
        var operation = PendingOperation()
        // Books an earlier edit of this call has already dealt with.
        var handled = Set<Int64>()
        var title = ""
        // Which book has which folder, kept up to date as this call moves books (FP41).
        var owners: FolderOwners?
        // An edit to an edition may change what tells it from the others (its title,
        // language, narrator or kind): the editions of its work are named afresh, in
        // this same operation. Those that are only renamed come after the edits asked for.
        let edits = namingEditions(in: edits)
        let asked = edits.prefix(askedCount)
        let prepared = try edits.map { edit -> PreparedEdit in
            guard !handled.contains(edit.bookId) else {
                return .failed("Another edit in the same save already changes that book")
            }
            let result = try prepareEdit(edit, pattern: pattern, owners: &owners, into: &operation)
            switch result {
            case .failed: break
            case .unchanged: handled.insert(edit.bookId)
            case .saved(let index, _, _):
                handled.insert(edit.bookId)
                title = operation.writes[index].book.title
            }
            return result
        }

        var books: [Book] = []
        let count = operation.writes.count
        if count > 0 {
            if operation.partsOrder != nil { try partsOrderCheckpoint?(.written) }
            operation.shelfRules = try rules(prepared.allSatisfy { if case .failed = $0 { false } else { true } })
            books = try commit(operation, label: label(count, title))
            if operation.partsOrder != nil {
                try partsOrderCheckpoint?(.committed)
                if !operation.leftPartsOut { removePartsOrderIntent() }
            }
        } else if operation.partsOrder == nil {
            // E12: nothing to commit; the journal and earlier undo data stay as they were.
            if !operation.leftFilesOut {
                if operation.recordsMoves { removeSaveRecord(operation.token) }
                removeUndoData(token: operation.token)
            }
        }

        return zip(asked, prepared).map { edit, result in
            switch result {
            case .failed(let reason):
                return .failed(bookId: edit.bookId, reason: reason)
            case .unchanged(let fields):
                return .saved(bookId: edit.bookId, refiled: false, appOnlyFields: fields, fileProblems: [])
            case .saved(let index, let refiled, let problems):
                return .saved(
                    bookId: edit.bookId, refiled: refiled,
                    appOnlyFields: Set(books[index].appOnlyFields), fileProblems: problems)
            }
        }
    }

    /// What became of one edit before the commit.
    private enum PreparedEdit {
        case failed(String)
        /// The edit asks for nothing the book does not already have.
        case unchanged(Set<MetadataField>)
        case saved(writeIndex: Int, refiled: Bool, problems: [FileProblem])
    }

    /// - Throws: Only what `partsOrderCheckpoint` throws.
    private func prepareEdit(
        _ edit: BookEdit, pattern: FolderPattern, owners: inout FolderOwners?,
        into operation: inout PendingOperation
    ) throws -> PreparedEdit {
        let book: Book
        let rows: [BookFile]
        do {
            guard let found = try store.book(id: edit.bookId) else {  // E1
                throw LibraryError.bookNotFound(edit.bookId)
            }
            book = found
            rows = try store.files(bookId: edit.bookId)
        } catch {
            return .failed(Self.reason(for: error))
        }
        var edit = edit
        // G1: no genre twice, each spelled as the library's list has it. A new name
        // that could not be told from two in a file's tag is refused.
        edit.metadata.genres = listedGenres(edit.metadata.genres)
        let added = edit.metadata.genres.filter { !book.genres.contains($0) }
        if let name = added.first(where: { GenreName.valid($0) == nil }) {
            return .failed("A genre's name cannot have a comma, a semicolon or a slash in it: \"\(name)\"")
        }
        // The rows as the edit leaves them: its audio files in the order it gives.
        var ordered = rows
        if let order = edit.audioOrder {
            guard !book.keptOutside || bringingIn.contains(edit.bookId) else {
                return .failed(MendReason.partsKeptOutside)
            }
            // There is one record of an order in progress.
            guard operation.partsOrder == nil else { return .failed("The parts of one book at a time can be put in order") }
            guard let inOrder = Self.rows(rows, audioOrder: order) else { return .failed(MendReason.partsChanged) }
            ordered = inOrder
        }
        if rows.isEmpty { return prepareEditWithoutFiles(edit, book: book, into: &operation) }
        // A book kept where its files are: they are never moved or written to, so the
        // edit is the catalogue's alone, as for a book with no files.
        if book.keptOutside, !bringingIn.contains(edit.bookId) {
            return prepareEditWithoutFiles(edit, book: book, keeping: rows, into: &operation)
        }

        // E2: the facts about the files are not editable.
        var metadata = edit.metadata
        metadata.durationSeconds = book.durationSeconds
        metadata.pageCount = book.pageCount
        // A change that was held while the drive was away is in the catalogue already:
        // the files are still to be given it.
        let metadataChanged = metadata != book.metadata || forcedWrites.contains(edit.bookId)
        // E7: files are opened only when what goes inside them changed.
        let writesTags = metadataChanged || edit.cover != .keep
        // For an order of the parts alone, only those whose number is not right for it.
        let written: Set<Int>
        do {
            written = writesTags ? Set(rows.indices) : edit.audioOrder == nil ? [] : try partsToNumber(in: ordered)
        } catch {
            return .failed(Self.reason(for: error))
        }

        // E3: plan over the files where they really are; a move that differs from its
        // source only in capitalisation is not made (`filingPlan`).
        let current = ordered.map { FilingSource(url: store.url(for: $0), role: $0.role) }
        var moves: [(index: Int, move: PlannedMove)] = []
        var folderPath = book.folderPath
        let plan = filingPlan(for: current, metadata: metadata, pattern: pattern, titleSuffix: edit.editionSuffix)
        // FP41: the folder the book would be filed in is another book's.
        var folderTaken = false
        if let plan {
            // E5: a book catalogued in place is only filed while all its files are there.
            let canFile = book.folderPath != nil
                || current.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) }
            if canFile, book.folderPath == nil || !plan.moves.isEmpty,
               isAnotherBooksFolder(plan.folder, for: book.id, kind: BookKind(of: current), owners: &owners) {
                // Not moved at all: it stays where it is, and is flagged.
                folderTaken = true
            } else if canFile {
                moves = plan.moves
                if book.folderPath == nil || !moves.isEmpty {
                    folderPath = store.storedPath(for: plan.folder)
                }
            }
        }

        // E4, E5: flagged while it cannot be filed or is not filed; cleared once an edit
        // has made it fileable or filed it, but never while one of its files is missing
        // from disk. Otherwise the flag is left as it is.
        let needsAttention: Bool
        if plan == nil || folderPath == nil || folderTaken {
            needsAttention = true
        } else if book.folderPath == nil || metadataChanged || !moves.isEmpty {
            needsAttention = book.needsAttention
                && !current.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) }
        } else {
            needsAttention = book.needsAttention
        }

        if written.isEmpty, ordered.map(\.id) == rows.map(\.id), moves.isEmpty,
           edit.tags == book.tags, edit.rating == book.rating,
           edit.editionKind == book.editionKind, edit.editionSuffix == book.editionSuffix,
           edit.customValues == book.customValues,
           needsAttention == book.needsAttention, folderPath == book.folderPath {
            return .unchanged(Set(book.appOnlyFields))
        }

        // E10: what undo needs is saved before anything is overwritten.
        var files = ordered.enumerated().map { index, row in
            workingFile(
                at: store.url(for: row), format: row.format, role: row.role, existing: row, read: written.contains(index))
        }
        let coversBefore: [CoverBefore?]
        let storedCoverBefore: String?
        do {
            coversBefore = try files.map {
                try coverBefore(of: $0, change: edit.cover, token: operation.token)
            }
            storedCoverBefore = try saveStoredCoverForUndo(bookId: edit.bookId, token: operation.token)
        } catch {
            return .failed(Self.reason(for: error))
        }

        // The marks of the book go with its parts. Worked out while nothing has been touched.
        var marks = MarksOfOrder()
        if edit.audioOrder != nil {
            do {
                marks = try marksOfOrder(of: edit.bookId, from: rows, to: files, written: written)
            } catch {
                return .failed(Self.reason(for: error))
            }
        }

        let partsBefore = Dictionary(
            zip(rows.map(\.id), Self.partPositions(for: rows.map(\.role))), uniquingKeysWith: { first, _ in first })
        if edit.audioOrder != nil {
            // The parts take each other's names: cut short, nothing would look missing.
            do {
                let intent = try partsOrderIntent(
                    of: edit.bookId, files, moves: moves.map { ($0.index, $0.move.to) }, written: written, token: operation.token,
                    states: files.indices.map { (partsBefore[ordered[$0].id] ?? nil, coversBefore[$0]) })
                try writePartsOrderIntent(intent)
                operation.partsOrder = intent
            } catch {
                return .failed(Self.reason(for: error))
            }
            try partsOrderCheckpoint?(.recorded)
        }

        // E6
        let records: [MoveRecord]
        do {
            // A copy leaves the files the catalogue has where they are.
            try stopIfTakenOver()
            if edit.audioOrder == nil, !moves.isEmpty, saveTransferMode == .move {
                try recordMoves(
                    of: edit.bookId, files, moves: moves.map { ($0.index, $0.move.to) }, written: written, token: operation.token,
                    states: files.indices.map { (partsBefore[ordered[$0].id] ?? nil, coversBefore[$0]) })
                operation.recordsMoves = true
            }
            records = try organiser.transfer(moves.map(\.move), mode: saveTransferMode, pruneRoot: layout.root)
        } catch {
            if edit.audioOrder == nil, Self.leftFilesOut(error) { operation.leftFilesOut = true }
            // Every file is where it was, or the record stays to say where it belongs.
            if edit.audioOrder != nil, !Self.leftFilesOut(error) {
                removePartsOrderIntent()
                operation.partsOrder = nil
            }
            return .failed(Self.reason(for: error))
        }
        for (index, move) in moves { files[index].url = move.to }
        if edit.audioOrder != nil { try partsOrderCheckpoint?(.moved) }
        // The folder is this book's from here on, for the edits of this call that follow.
        if folderPath != book.folderPath, let folderPath, let id = book.id {
            owners?.set(folderKey(store.url(forFolder: folderPath)), for: id, kind: BookKind(of: current))
        }

        // E7, E8
        var updated = book
        if !written.isEmpty {
            let parts = Self.partPositions(for: files.map(\.role))
            for index in files.indices where written.contains(index) {
                // Put back by another Mac, a name is another file's: the commit says so.
                if currentWork?.wasTakenAway == true { break }
                writeTags(
                    metadata, cover: edit.cover, part: parts[index], to: &files[index],
                    restorePart: partsBefore[ordered[index].id] ?? nil, coverBefore: coversBefore[index],
                    token: operation.token)
                if edit.audioOrder != nil { try partsOrderCheckpoint?(.tagged(files.filter(\.wasWritten).count)) }
            }
            // E9: from what the writes really stored.
            let hasStoredCover: Bool
            switch edit.cover {
            case .set: hasStoredCover = true
            case .remove: hasStoredCover = false
            case .keep: hasStoredCover = false  // decided below
            }
            var fields = Self.appOnlyFields(files: files, hasStoredCover: hasStoredCover)
            if edit.cover == .keep, book.appOnlyFields.contains(.cover) { fields.append(.cover) }
            updated.appOnlyFields = fields
        }
        updated.metadata = metadata
        updated.editionSuffix = edit.editionSuffix
        // Brought in: once it has a folder of the library's, it is a book of the library.
        if folderPath != nil, !folderTaken { updated.keptOutside = false }
        if !written.isEmpty { updated.genreTag = Self.genreTag(after: files, of: updated, recorded: book.genreTag) }
        // The length is not editable, but what the files were just read to hold counts.
        if !written.isEmpty { updated.durationSeconds = Self.remeasuredDuration(files, recorded: book.durationSeconds) }
        Self.keepAudibleIdInStep(&updated, asinBefore: book.asin)
        updated.tags = edit.tags
        updated.rating = edit.rating
        // In the catalogue only: no file is opened for it.
        updated.editionKind = edit.editionKind
        updated.customValues = edit.customValues
        updated.folderPath = folderPath
        updated.needsAttention = needsAttention

        var newRows = bookFiles(files)
        if edit.audioOrder != nil { Self.forgetComparison(of: &newRows, dropping: .partsOrder) }

        operation.add(
            .init(book: updated, files: newRows),
            snapshot: BookSnapshot(
                bookId: edit.bookId, bookBefore: book, filesBefore: rows,
                fileStates: files.compactMap(\.state), storedCoverBefore: storedCoverBefore),
            storedCover: edit.cover, records: records)
        if edit.audioOrder != nil { (operation.partsMove, operation.partsOrdered) = (marks.move, marks.unmarked) }
        var problems = Self.fileProblems(files)
        if let withoutLength = marks.withoutLength {
            problems.append(
                FileProblem(file: files[withoutLength].url.lastPathComponent, reason: MendReason.marksLeft, isNote: true))
        }
        return .saved(writeIndex: operation.writes.count - 1, refiled: !moves.isEmpty, problems: problems)
    }

    /// An edit to a book with no files (one owned elsewhere): only the database and the
    /// stored cover change. There are no tags to write and nothing to file, so no file
    /// problems and nothing "in the app only"; and the book is never flagged for lacking
    /// what filing would need (a title, an author), since it is not filed. A flag it
    /// already has is left alone.
    ///
    /// `rows`: the files of a book that is kept where they are, outside the library.
    /// They are carried through untouched.
    private func prepareEditWithoutFiles(
        _ edit: BookEdit, book: Book, keeping rows: [BookFile] = [], into operation: inout PendingOperation
    ) -> PreparedEdit {
        // E2 holds here too: the length and page count are not editable. For a book
        // with no audio file the length is the one it was added with.
        var metadata = edit.metadata
        metadata.durationSeconds = book.durationSeconds
        metadata.pageCount = book.pageCount
        if metadata == book.metadata, edit.cover == .keep, edit.tags == book.tags, edit.rating == book.rating,
           edit.editionKind == book.editionKind, edit.editionSuffix == book.editionSuffix,
           edit.customValues == book.customValues {
            return .unchanged([])
        }

        // E10
        let storedCoverBefore: String?
        do {
            storedCoverBefore = try saveStoredCoverForUndo(bookId: edit.bookId, token: operation.token)
        } catch {
            return .failed(Self.reason(for: error))
        }

        var updated = book
        updated.metadata = metadata
        updated.editionSuffix = edit.editionSuffix
        Self.keepAudibleIdInStep(&updated, asinBefore: book.asin)
        updated.tags = edit.tags
        updated.rating = edit.rating
        updated.editionKind = edit.editionKind
        updated.customValues = edit.customValues
        updated.appOnlyFields = []
        operation.add(
            .init(book: updated, files: rows),
            snapshot: BookSnapshot(
                bookId: edit.bookId, bookBefore: book, filesBefore: rows, fileStates: [],
                storedCoverBefore: storedCoverBefore),
            storedCover: edit.cover, records: [])
        return .saved(writeIndex: operation.writes.count - 1, refiled: false, problems: [])
    }

    /// A book's ASIN is its Audible ID: when it changes, the item ID of each of the
    /// book's Audible copies changes with it, and clearing it clears theirs. So what
    /// opens on the Audible website is always the book the ASIN names. Nothing changes
    /// when the ASIN is as it was (ignoring surrounding spaces).
    static func keepAudibleIdInStep(_ book: inout Book, asinBefore: String?) {
        func tidy(_ text: String?) -> String? {
            let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let now = tidy(book.asin)
        guard now != tidy(asinBefore) else { return }
        book.externalCopies = book.externalCopies.map { copy in
            var copy = copy
            if copy.kind == .audible { copy.itemId = now }
            return copy
        }
    }
}

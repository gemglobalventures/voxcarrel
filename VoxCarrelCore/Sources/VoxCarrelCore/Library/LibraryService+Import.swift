import Foundation

extension LibraryService {
    /// Imports reviewed candidates. One undoable operation.
    ///
    /// Items are handled in order and independently: one that cannot be imported gets
    /// `.failed` and is left exactly as it was. Throws only when the library's folder
    /// pattern cannot be read, before anything is done, or when the database commit
    /// fails, in which case everything the call did is reversed.
    ///
    /// - Parameter progress: Called as each item is done with, whether it came in or
    ///   not, with how many are done and how many there are.
    public func importItems(
        _ items: [ImportItem], options: ImportOptions = ImportOptions(),
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> ImportResult {
        try refuseWhileLayoutChangeIsInterrupted()
        let work = try startWork()
        defer { withExtendedLifetime(work) {} }
        let pattern = try folderPattern()
        var operation = PendingOperation()
        // Books already changed by an earlier item of this call.
        var targets = Set<Int64>()
        var seen = Set<String>()
        // For each book whose audio is being replaced in this call, the audio it had.
        var retiring: [Int64: [(role: FileRole, old: [BookFile])]] = [:]
        // For each book that gains another edition in this call, the work the two are of.
        var editionKeys: [Int64: String] = [:]
        // Which book has which folder, kept up to date as this call files and moves
        // books: a book already in the library is never filed, or re-filed, into
        // another book's folder (FP41).
        var folderOwners: FolderOwners? = try folderOwners()
        // Worked out for every item before anything moves: a path is resolved through
        // the folders that exist, so it would read differently once its file has gone.
        let itemPaths = items.map { $0.candidate.files.map { Self.comparablePath($0.url) } }
        // Every file that already belongs to a library book and has the name of a file
        // of these items: only those are resolved and compared, not every file of the
        // library, which took seconds for each import of one book.
        let names = Set(itemPaths.joined().map { URL(fileURLWithPath: $0).lastPathComponent })
        var owners: [String: Int64] = [:]
        for (bookId, url) in try store.bookFileLocations(named: names) {
            owners[Self.comparablePath(url)] = bookId
        }
        var done = 0
        let prepared = zip(items, itemPaths).map { item, paths -> PreparedItem in
            defer {
                seen.formUnion(paths)
                done += 1
                progress?(done, items.count)
            }
            if let reason = claimedFile(of: item, paths: paths, owners: owners, seen: seen) {
                return .failed(reason)
            }
            switch item.target {
            case .newBook:
                let result = prepareNewBook(
                    item, options: options, pattern: pattern, owners: &folderOwners, into: &operation)
                // A book of this call has no id yet: it holds its folder under a stand-in.
                if case .imported(let index, _) = result, let path = operation.writes[index].book.folderPath {
                    folderOwners?.set(
                        folderKey(store.url(forFolder: path)), for: Int64(-1 - index),
                        kind: BookKind(of: item.candidate.files))
                }
                return result
            case .edition(let original):
                guard let first = try? store.book(id: original) else {
                    return .failed("The book this is another edition of is no longer in the library")
                }
                let key = first.workKey ?? editionKeys[original] ?? UUID().uuidString
                editionKeys[original] = key
                // What its folder is to say, worked out with the editions there are.
                var prospective = Book(metadata: item.candidate.metadata)
                prospective.id = -1
                prospective.editionKind = Self.statedEditionKind(of: item.candidate)
                // Only the work's own editions are read, not the whole library for each item.
                let others = first.workKey.flatMap { key in try? store.books(ofWorks: [key]) } ?? [first]
                let suffix = Self.editionSuffixes(of: others + [prospective])[-1] ?? nil
                let result = prepareNewBook(
                    item, options: options, pattern: pattern, owners: &folderOwners, into: &operation,
                    edition: (key, suffix))
                if case .imported(let index, _) = result, let path = operation.writes[index].book.folderPath {
                    folderOwners?.set(
                        folderKey(store.url(forFolder: path)), for: Int64(-1 - index),
                        kind: BookKind(of: item.candidate.files))
                }
                return result
            case .replacingAudio, .replacingEbook, .replacingAudioAndEbook:
                guard let (bookId, roles) = item.target.replacement else { return .failed("The book was not saved") }
                guard !targets.contains(bookId) else {
                    return .failed("Another item of this import already adds files to that book")
                }
                // What is to be retired is settled before anything is added.
                var old: [(role: FileRole, old: [BookFile])] = []
                for role in roles {
                    let answer = role == .audio
                        ? audioToRetire(ofBook: bookId, for: item.candidate)
                        : ebookToRetire(ofBook: bookId, for: item.candidate)
                    switch answer {
                    case .failure(let refusal): return .failed(refusal.reason)
                    case .success(let files): old.append((role, files))
                    }
                }
                let result = prepareExistingBook(
                    item, bookId: bookId, options: options, pattern: pattern, owners: &folderOwners,
                    into: &operation)
                if case .imported = result {
                    targets.insert(bookId)
                    retiring[bookId] = old
                }
                return result
            case .existing(let bookId):
                guard !targets.contains(bookId) else {
                    return .failed("Another item of this import already adds files to that book")
                }
                let result = prepareExistingBook(
                    item, bookId: bookId, options: options, pattern: pattern, owners: &folderOwners,
                    into: &operation)
                if case .imported(let index, _) = result {
                    targets.insert(bookId)
                    // Where the book is now, if adding the files filed or re-filed it.
                    if let path = operation.writes[index].book.folderPath {
                        folderOwners?.set(folderKey(store.url(forFolder: path)), for: bookId)
                    }
                }
                return result
            }
        }

        let count = operation.writes.count
        guard count > 0 else {
            // Nothing to commit: the journal and earlier undo data stay as they were.
            removeUndoData(token: operation.token)
            return ImportResult(outcomes: prepared.map(\.failureOutcome))
        }

        let books = try commit(operation, label: count == 1 ? "Import 1 book" : "Import \(count) books")
        // The new audio is in: the audio it replaces is retired, book by book, and what
        // could not be is said with that book.
        var retireProblems: [Int64: [FileProblem]] = [:]
        for (bookId, kinds) in retiring.sorted(by: { $0.key < $1.key }) {
            for kind in kinds { retireProblems[bookId, default: []] += retire(kind.old, role: kind.role, ofBook: bookId) }
        }
        // The books that gained an edition are tied to it, and where they share its
        // title their folders are named to tell them apart: an operation of its own,
        // undone by itself.
        for (original, key) in editionKeys.sorted(by: { $0.key < $1.key }) {
            if (try? store.book(id: original))??.workKey == nil { try? store.setWorkKey(key, bookIds: [original]) }
        }
        nameEditionFolders(ofWorks: Set(editionKeys.values))
        // Only the works' editions are read, all of them at once.
        if !editionKeys.isEmpty, let editions = try? store.books(ofWorks: Set(editionKeys.values)) {
            refreshDetailsFiles(ofBooks: editions.compactMap(\.id))
        }
        return ImportResult(outcomes: prepared.map { item in
            switch item {
            case .failed(let reason):
                return .failed(reason: reason)
            case .imported(let index, let problems):
                return books[index].id.map { .imported(bookId: $0, fileProblems: problems + (retireProblems[$0] ?? [])) }
                    ?? .failed(reason: "The book was not saved")
            case .needsAttention(let index):
                return books[index].id.map { .needsAttention(bookId: $0) }
                    ?? .failed(reason: "The book was not saved")
            }
        })
    }

    /// What became of one item before the commit. Indexes point into the operation's writes.
    enum PreparedItem {
        case failed(String)
        case imported(writeIndex: Int, problems: [FileProblem])
        case needsAttention(writeIndex: Int)

        var failureOutcome: ImportOutcome {
            if case .failed(let reason) = self { return .failed(reason: reason) }
            return .failed(reason: "Nothing was imported")
        }
    }

    /// Why an item may not have one of its files: the file already belongs to a library
    /// book, or an earlier item of the same call has it. Nil when all are free.
    private func claimedFile(
        of item: ImportItem, paths: [String], owners: [String: Int64], seen: Set<String>
    ) -> String? {
        for (file, path) in zip(item.candidate.files, paths) {
            let name = "\"\(file.url.lastPathComponent)\""
            if let owner = owners[path] {
                if case .existing(let target) = item.target, target == owner {
                    return "\(name) already belongs to that book"
                }
                let title = (try? store.book(id: owner))?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return "\(name) already belongs to "
                    + (title.isEmpty ? "another book in the library" : "the book \"\(title)\" in the library")
            }
            if seen.contains(path) {
                return "\(name) is also in an earlier item of this import"
            }
        }
        return nil
    }

    /// The candidate's files, checked and read once each. Throws a readable reason.
    func workingFiles(for candidate: CandidateBook) throws -> [WorkingFile] {
        guard !candidate.files.isEmpty else { throw ItemFailure("There are no files to import") }
        return try candidate.files.map { file in
            let name = file.url.lastPathComponent
            guard let format = FileFormat(url: file.url) else {
                throw ItemFailure("\"\(name)\" is not a kind of file VoxCarrel can import")
            }
            // As `setRole` (M1): audio formats are always audio; ebook formats are an
            // ebook or an extra.
            if format.defaultRole == .audio, file.role != .audio {
                throw ItemFailure("\"\(name)\" is an audio file, so it cannot be an ebook or an extra")
            }
            if format.defaultRole != .audio, file.role == .audio {
                throw ItemFailure("\"\(name)\" is not an audio file, so it cannot be an audio part")
            }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.url.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue
            else { throw ItemFailure("The file \"\(name)\" could not be found (\(file.url.path))") }
            return workingFile(at: file.url, format: format, role: file.role)
        }
    }

    /// A reason one item failed, already worded for a person.
    struct ItemFailure: Error {
        var reason: String
        init(_ reason: String) { self.reason = reason }
    }

    static func reason(for error: Error) -> String {
        (error as? ItemFailure)?.reason ?? describe(error)
    }

    // MARK: A new book

    /// - Parameter edition: For a book that is another edition of one in the library:
    ///   the work the two are of, and what this one's folder says after its title.
    private func prepareNewBook(
        _ item: ImportItem, options: ImportOptions, pattern: FolderPattern, owners: inout FolderOwners?,
        into operation: inout PendingOperation, edition: (workKey: String, suffix: String?)? = nil
    ) -> PreparedItem {
        var candidate = item.candidate
        // G1: no genre twice, each spelled as the library's list has it.
        candidate.metadata.genres = listedGenres(candidate.metadata.genres)
        var files: [WorkingFile]
        do {
            files = try workingFiles(for: candidate)  // I3
        } catch {
            return .failed(Self.reason(for: error))
        }

        // I7: facts about the files come from the files.
        var metadata = candidate.metadata
        metadata.durationSeconds = Self.totalDuration(files)
        metadata.pageCount = candidate.metadata.pageCount
            ?? files.first { $0.format == .pdf && $0.before != nil }?.before?.metadata.pageCount

        // I8: which cover the app keeps for the book.
        let storedCover: CoverImage?
        switch item.cover {
        case .set(let image): storedCover = image
        case .keep: storedCover = Self.firstCover(in: files)
        case .remove: storedCover = nil
        }

        if options.leavesInPlace {
            // Catalogued where it is, and kept there: no file is moved, copied or
            // written. What was reviewed lives in the catalogue, and the cover with it.
            for index in files.indices { files[index].holdsCover = files[index].holdsCover && item.cover == .keep }
            var book = Book(metadata: metadata, folderPath: nil, needsAttention: false)
            book.keptOutside = true
            book.workKey = edition?.workKey
            book.editionSuffix = edition?.suffix
            book.editionKind = Self.statedEditionKind(of: candidate)
            book.partsAppearMissing = Self.partsAppearMissing(in: candidate)
            book.genreTag = Self.genreTagRead(from: files)
            operation.add(
                .init(book: book, files: bookFiles(files)),
                snapshot: BookSnapshot(
                    bookId: 0, bookBefore: nil, filesBefore: [], fileStates: [], storedCoverBefore: nil),
                storedCover: storedCover.map { .set($0) } ?? .keep, records: [])
            return .imported(writeIndex: operation.writes.count - 1, problems: [])
        }

        let sources = candidate.files.map { FilingSource(url: $0.url, role: $0.role) }
        guard let plan = filingPlan(
            for: sources, metadata: candidate.metadata, pattern: pattern, titleSuffix: edition?.suffix)
        else {
            // I2: cannot be filed. Catalogued where it is; no file is moved or written,
            // so the reviewed text lives in the database only.
            if case .set = item.cover {
                for index in files.indices { files[index].holdsCover = false }
            }
            var book = Book(metadata: metadata, folderPath: nil, needsAttention: true)
            book.workKey = edition?.workKey
            book.editionSuffix = edition?.suffix
            book.editionKind = Self.statedEditionKind(of: candidate)
            book.partsAppearMissing = Self.partsAppearMissing(in: candidate)
            book.appOnlyFields = Self.appOnlyFields(files: files, hasStoredCover: storedCover != nil)
            book.genreTag = Self.genreTagRead(from: files)
            operation.add(
                .init(book: book, files: bookFiles(files)),
                snapshot: BookSnapshot(
                    bookId: 0, bookBefore: nil, filesBefore: [], fileStates: [], storedCoverBefore: nil),
                storedCover: storedCover.map { .set($0) } ?? .keep, records: [])
            return .needsAttention(writeIndex: operation.writes.count - 1)
        }

        // FP41: a new book is not filed into the folder of another book, one already
        // in the library or one imported earlier in this call. Nothing has moved.
        if isAnotherBooksFolder(plan.folder, for: nil, kind: BookKind(of: sources), owners: &owners) {
            return .failed(Self.newBookFolderTakenReason)
        }

        // Covers about to be replaced or removed inside the files are saved for undo
        // before anything moves, so a failure here leaves the item untouched.
        var coversBefore: [CoverBefore?]
        do {
            coversBefore = try files.map {
                try coverBefore(of: $0, change: item.cover, token: operation.token)
            }
        } catch {
            return .failed(Self.reason(for: error))
        }

        // I4. A file that is already where it belongs (whatever its capitalisation) stays.
        let records: [MoveRecord]
        do {
            records = try organiser.transfer(plan.moves.map(\.move), mode: options.mode, pruneRoot: layout.root)
        } catch {
            return .failed(Self.reason(for: error))
        }
        for index in files.indices { files[index].url = plan.locations[index] }

        // I5, I6
        let parts = Self.partPositions(for: files.map(\.role))
        for index in files.indices {
            writeTags(
                candidate.metadata, cover: item.cover, part: parts[index], to: &files[index],
                restorePart: parts[index], coverBefore: coversBefore[index], token: operation.token)
        }

        var book = Book(metadata: metadata, folderPath: store.storedPath(for: plan.folder))
        // Audio that says which shop it was bought from: the book is held there too, bought.
        if let audio = files.first(where: { $0.role == .audio }), let shop = AudioTagIO.shopMark(of: audio.url) {
            book.externalCopies = [ExternalCopy(kind: shop, form: .audio, holding: .purchased)]
        }
        book.workKey = edition?.workKey
        book.editionSuffix = edition?.suffix
        book.editionKind = Self.statedEditionKind(of: candidate)
        book.partsAppearMissing = Self.partsAppearMissing(in: candidate)
        book.appOnlyFields = Self.appOnlyFields(files: files, hasStoredCover: storedCover != nil)  // I9
        book.genreTag = Self.genreTag(after: files, of: book, recorded: Self.genreTagRead(from: files))
        operation.add(
            .init(book: book, files: bookFiles(files)),  // I10
            snapshot: BookSnapshot(
                bookId: 0, bookBefore: nil, filesBefore: [], fileStates: files.compactMap(\.state),
                storedCoverBefore: nil),
            storedCover: storedCover.map { .set($0) } ?? .keep, records: records)
        return .imported(writeIndex: operation.writes.count - 1, problems: Self.fileProblems(files))
    }

    // MARK: Into an existing book

    /// More files for a book that is kept where its files are: they are catalogued
    /// where they are too, after the book's own of their kind. Nothing is moved, copied
    /// or written.
    private func prepareFilesKeptOutside(
        _ item: ImportItem, book: Book, bookId: Int64, into operation: inout PendingOperation
    ) -> PreparedItem {
        do {
            let rows = try store.files(bookId: bookId)
            let existing = workingFiles(for: rows)
            let added = try workingFiles(for: item.candidate)
            let current = Set(existing.map { $0.url.standardizedFileURL.path })
            if let own = added.first(where: { current.contains($0.url.standardizedFileURL.path) }) {
                throw ItemFailure("\"\(own.url.lastPathComponent)\" already belongs to that book")
            }
            let files = [FileRole.audio, .ebook, .extra].flatMap { role in
                existing.filter { $0.role == role } + added.filter { $0.role == role }
            }
            var updated = book
            // The length is that of all its audio together.
            if added.contains(where: { $0.role == .audio }) { updated.durationSeconds = Self.totalDuration(files) }
            operation.add(
                .init(book: updated, files: bookFiles(files)),
                snapshot: BookSnapshot(
                    bookId: bookId, bookBefore: book, filesBefore: rows, fileStates: [], storedCoverBefore: nil),
                storedCover: .keep, records: [])
            return .imported(writeIndex: operation.writes.count - 1, problems: [])
        } catch {
            return .failed(Self.reason(for: error))
        }
    }

    private func prepareExistingBook(
        _ item: ImportItem, bookId: Int64, options: ImportOptions, pattern: FolderPattern,
        owners: inout FolderOwners?, into operation: inout PendingOperation
    ) -> PreparedItem {
        let book: Book
        let rows: [BookFile]
        var folder: URL
        var files: [WorkingFile]
        let storedCoverBefore: String?
        let hadStoredCover = covers.url(for: bookId) != nil
        // A book kept where its files are takes more files the same way: catalogued
        // where they are, nothing moved or written.
        if let entry = try? store.book(id: bookId), entry.keptOutside {
            return prepareFilesKeptOutside(item, book: entry, bookId: bookId, into: &operation)
        }
        // Files that are to stay where they are cannot join a book that is filed in
        // the library: its files are all in its own folder.
        if options.leavesInPlace {
            return .failed(
                "Files that are left where they are cannot be added to a book that is filed in the library. "
                    + "Import them without \"Leave the files where they are\", or as a book of their own")
        }
        // A book that has no files yet (one owned elsewhere) is not filed anywhere: its
        // first files are filed from its own details, as a new book's would be.
        if let entry = try? store.book(id: bookId), entry.folderPath == nil, !entry.needsAttention,
           (try? store.files(bookId: bookId))?.isEmpty == true {
            return prepareFirstFiles(
                item, book: entry, bookId: bookId, options: options, pattern: pattern, owners: &owners,
                into: &operation)
        }
        do {
            // A1, A7
            guard let found = try store.book(id: bookId) else { throw LibraryError.bookNotFound(bookId) }
            guard !found.needsAttention, let folderPath = found.folderPath else {
                throw ItemFailure(
                    "\"\(found.title)\" has not been filed in the library yet, so files cannot be added to it")
            }
            book = found
            rows = try store.files(bookId: bookId)
            folder = store.url(forFolder: folderPath)

            // A5: existing files are read afresh, new ones for the first time (I3).
            let existing = workingFiles(for: rows)
            let added = try workingFiles(for: item.candidate)
            let current = Set(existing.map { $0.url.standardizedFileURL.path })
            if let own = added.first(where: { current.contains($0.url.standardizedFileURL.path) }) {
                throw ItemFailure("\"\(own.url.lastPathComponent)\" already belongs to that book")
            }
            // A2: audio, then ebooks, then extras; new files after the existing ones of their kind.
            files = [FileRole.audio, .ebook, .extra].flatMap { role in
                existing.filter { $0.role == role } + added.filter { $0.role == role }
            }
            storedCoverBefore = try saveStoredCoverForUndo(bookId: bookId, token: operation.token)
        } catch {
            return .failed(Self.reason(for: error))
        }

        // The folder pattern may file a book by whether it has audio. When these files
        // change that, the pattern files the book somewhere else, and the whole book
        // goes there as part of this item: its own files are moved with the new ones.
        let kindBefore = BookKind(of: rows)
        let kind = BookKind(of: files)
        var refiledFolder: URL?
        // FP41: the folder the book would be re-filed in is another book's. It is then
        // not re-filed: the new files join it where it is, and it is flagged.
        var folderTaken = false
        if kindBefore != kind {
            func filed(_ kind: BookKind) -> String? {
                Self.relativeFolder(for: book.metadata, kind: kind, pattern: pattern, titleSuffix: book.editionSuffix)
            }
            if let now = filed(kind), now != filed(kindBefore),
               let target = bookFolder(
                   for: book.metadata, kind: kind, pattern: pattern, titleSuffix: book.editionSuffix) {
                if isAnotherBooksFolder(target, for: bookId, kind: kind, owners: &owners) {
                    folderTaken = true
                } else {
                    refiledFolder = target
                }
            }
        }
        if let refiledFolder { folder = refiledFolder }

        // A2: names are planned over the whole book, in its present folder (or the one
        // it is re-filed in). A file whose planned name differs from the one it has only
        // in capitalisation is left alone.
        let plan = filingPlan(
            for: files.map { FilingSource(url: $0.url, role: $0.role) }, metadata: book.metadata, kind: kind,
            folder: folder)
        let moves = plan.moves.map(\.move)

        // A2, A3: one all-or-nothing batch. In copy mode only the new files are copied;
        // existing files that need a new name are moved first.
        let records: [MoveRecord]
        do {
            if options.mode == .move {
                records = try organiser.transfer(moves, mode: .move, pruneRoot: layout.root)
            } else {
                let renames = plan.moves.filter { files[$0.index].existing != nil }.map(\.move)
                let arrivals = plan.moves.filter { files[$0.index].existing == nil }.map(\.move)
                let renamed = try organiser.transfer(renames, mode: .move, pruneRoot: layout.root)
                do {
                    records = renamed + (try organiser.transfer(arrivals, mode: .copy))
                } catch {
                    do {
                        try organiser.undo(renamed)
                    } catch let undoError {
                        throw ItemFailure(
                            Self.describe(error) + ". The book's own files were renamed and could not "
                                + "be renamed back: " + Self.describe(undoError))
                    }
                    throw error
                }
            }
        } catch {
            return .failed(Self.reason(for: error))
        }
        for index in files.indices { files[index].url = plan.locations[index] }

        // A4: the book's metadata goes into the new files, and into the existing audio
        // files too when the number of parts changed.
        let partsBefore = Self.partPositions(for: rows.map(\.role))
        let partBefore = Dictionary(
            uniqueKeysWithValues: zip(rows, partsBefore).compactMap { row, part in
                row.id.map { ($0, part) }
            })
        let partsAfter = Self.partPositions(for: files.map(\.role))
        let audioCountChanged = rows.filter { $0.role == .audio }.count
            != files.filter { $0.role == .audio }.count
        for index in files.indices {
            let file = files[index]
            let restorePart: PartPosition?
            if let row = file.existing {
                guard file.role == .audio, audioCountChanged else { continue }
                restorePart = row.id.flatMap { partBefore[$0] } ?? nil
            } else {
                restorePart = partsAfter[index]
            }
            writeTags(
                book.metadata, cover: .keep, part: partsAfter[index], to: &files[index],
                restorePart: restorePart, coverBefore: nil, token: operation.token)
        }

        // A5. The duration is only recomputed when every audio file could be read: a
        // sum over some of the parts would be wrong, so the previous value is kept.
        var updated = book
        if refiledFolder != nil { updated.folderPath = store.storedPath(for: plan.folder) }
        if folderTaken { updated.needsAttention = true }
        let audio = files.filter { $0.role == .audio }
        if audio.allSatisfy({ $0.before?.metadata.durationSeconds != nil }),
           let duration = Self.totalDuration(files) {
            updated.durationSeconds = duration
        }
        if updated.pageCount == nil {
            updated.pageCount = files.first {
                $0.existing == nil && $0.format == .pdf && $0.before != nil
            }?.before?.metadata.pageCount
        }
        let newCover = hadStoredCover ? nil : Self.firstCover(in: files.filter { $0.existing == nil })
        // A8
        updated.appOnlyFields = Self.appOnlyFields(
            files: files, hasStoredCover: hadStoredCover || newCover != nil)
        // A book that had no file to hold a genre has the tag of the files it is given.
        let hadHolder = rows.contains {
            $0.role != .extra && FileMetadataIO.storableFields(for: $0.format).contains(.genre)
        }
        updated.genreTag = Self.genreTag(
            after: files, of: updated,
            recorded: hadHolder ? book.genreTag : Self.genreTagRead(from: files.filter { $0.existing == nil }))

        operation.add(
            .init(book: updated, files: bookFiles(files)),
            snapshot: BookSnapshot(  // A6
                bookId: bookId, bookBefore: book, filesBefore: rows,
                fileStates: files.compactMap(\.state), storedCoverBefore: storedCoverBefore),
            storedCover: newCover.map { .set($0) } ?? .keep, records: records)
        return .imported(writeIndex: operation.writes.count - 1, problems: Self.fileProblems(files))
    }

    // MARK: Into a book that has no files yet

    /// The first files of a book that is in the library without any (one owned
    /// elsewhere). The book is filed exactly as a new book with its details would be,
    /// by the same planner: its folder is made and the files are named.
    ///
    /// Nothing a file says about the book is lost. The book's details are kept, and
    /// each one it lacks is taken from the files (`filledIn`); the result is stored on
    /// the book and written into every file, so no tag is ever replaced by nothing. The
    /// item's own reviewed metadata and cover are not used, as for any book already in
    /// the library. The book keeps its external copies. Its stored cover goes into the
    /// files where they can hold one; when it has none the files keep theirs and the
    /// first of them becomes the book's.
    ///
    /// All or nothing: if the book cannot be filed (neither it nor its files name an
    /// author, say, or the folder it belongs in is another book's: FP41) or a file
    /// cannot be transferred, the item fails and nothing has moved. Undo takes the files back out with the tags and covers they had, and
    /// leaves the book as the entry with no files it was.
    private func prepareFirstFiles(
        _ item: ImportItem, book: Book, bookId: Int64, options: ImportOptions, pattern: FolderPattern,
        owners: inout FolderOwners?, into operation: inout PendingOperation
    ) -> PreparedItem {
        var files: [WorkingFile]
        do {
            files = try workingFiles(for: item.candidate)  // I3
        } catch {
            return .failed(Self.reason(for: error))
        }

        // The book's details, with what it lacks taken from the files.
        let details = Self.filledIn(book.metadata, from: files)

        let sources = item.candidate.files.map { FilingSource(url: $0.url, role: $0.role) }
        guard let plan = filingPlan(for: sources, metadata: details, pattern: pattern) else {
            let title = details.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = title.isEmpty ? "That book" : "“\(title)”"
            // What the folder pattern needs beyond a title and an author is said in its own words.
            let kind = BookKind(of: sources)
            let missing = Self.missingTokens(for: details, kind: kind, pattern: pattern)
            // The pattern can file it, but under one of the library's own names.
            if missing.isEmpty, let reason = unfiledReason(for: details, kind: kind, pattern: pattern) {
                return .failed("\(name) cannot be filed yet, so files cannot be added to it. \(reason)")
            }
            guard !missing.isEmpty, Set(missing).isSubset(of: [.author, .title]) else {
                return .failed(
                    "\(name) cannot be filed yet, so files cannot be added to it. "
                        + FolderPattern.unfiledReason(missing: missing))
            }
            let hasAuthor = !(details.authors.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return .failed(
                hasAuthor
                    ? "\(name) cannot be filed under its title and author, so files cannot be added to it yet"
                    : "\(name) has no author, and neither have these files, so they cannot be filed: "
                        + "give the book an author first")
        }

        // FP41: the book has no folder yet, and is not given another book's.
        if isAnotherBooksFolder(plan.folder, for: bookId, kind: BookKind(of: sources), owners: &owners) {
            let title = details.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(
                "\(title.isEmpty ? "That book" : "“\(title)”") cannot be filed yet, so files cannot be added to it. "
                    + Self.folderTakenReason)
        }

        // What undo needs is saved before anything moves, so a failure here leaves the
        // item untouched.
        let stored = covers.image(for: bookId)
        let cover: CoverChange = stored.map { .set($0) } ?? .keep
        let coversBefore: [CoverBefore?]
        let storedCoverBefore: String?
        do {
            coversBefore = try files.map { try coverBefore(of: $0, change: cover, token: operation.token) }
            storedCoverBefore = try saveStoredCoverForUndo(bookId: bookId, token: operation.token)
        } catch {
            return .failed(Self.reason(for: error))
        }

        // I4
        let records: [MoveRecord]
        do {
            records = try organiser.transfer(plan.moves.map(\.move), mode: options.mode, pruneRoot: layout.root)
        } catch {
            return .failed(Self.reason(for: error))
        }
        for index in files.indices { files[index].url = plan.locations[index] }

        // I5, I6, with the book's details.
        let parts = Self.partPositions(for: files.map(\.role))
        for index in files.indices {
            writeTags(
                details, cover: cover, part: parts[index], to: &files[index],
                restorePart: parts[index], coverBefore: coversBefore[index], token: operation.token)
        }

        var updated = book
        // The facts about the files are not details: they are settled below.
        var kept = details
        kept.durationSeconds = book.durationSeconds
        kept.pageCount = book.pageCount
        updated.metadata = kept
        updated.folderPath = store.storedPath(for: plan.folder)
        // As A5: once there are audio files the length is theirs, when every one could
        // be read. Until then (and for ebooks alone) it stays as the book was added.
        let audio = files.filter { $0.role == .audio }
        if !audio.isEmpty, audio.allSatisfy({ $0.before?.metadata.durationSeconds != nil }),
           let duration = Self.totalDuration(files) {
            updated.durationSeconds = duration
        }
        if updated.pageCount == nil {
            updated.pageCount = files.first { $0.format == .pdf && $0.before != nil }?.before?.metadata.pageCount
        }
        let newCover = stored == nil ? Self.firstCover(in: files) : nil
        updated.appOnlyFields = Self.appOnlyFields(files: files, hasStoredCover: stored != nil || newCover != nil)
        updated.genreTag = Self.genreTag(after: files, of: updated, recorded: Self.genreTagRead(from: files))

        operation.add(
            .init(book: updated, files: bookFiles(files)),
            snapshot: BookSnapshot(
                bookId: bookId, bookBefore: book, filesBefore: [], fileStates: files.compactMap(\.state),
                storedCoverBefore: storedCoverBefore),
            storedCover: newCover.map { .set($0) } ?? .keep, records: records)
        return .imported(writeIndex: operation.writes.count - 1, problems: Self.fileProblems(files))
    }

    /// A book's details with each one it lacks taken from its files: the book's own
    /// value wherever it has one, otherwise that of the first file, in filing order
    /// (audio parts, then ebooks), that has one. Extras and files that could not be read
    /// say nothing. The length and the page count are left as the book has them.
    ///
    /// A series and its number go together: a number is only taken from a file that
    /// names the series the book ends up in.
    static func filledIn(_ book: BookMetadata, from files: [WorkingFile]) -> BookMetadata {
        filledIn(
            book,
            fromDetails: (files.filter { $0.role == .audio } + files.filter { $0.role == .ebook })
                .compactMap { $0.before?.metadata })
    }

    /// A book's details with each one it lacks taken from the first of `said`, in order,
    /// that has it. The length and the page count are left as the book has them, and a
    /// series' number is only taken from details that name the series the book ends up in.
    static func filledIn(_ book: BookMetadata, fromDetails said: [BookMetadata]) -> BookMetadata {
        func text(_ value: String?) -> String? {
            let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : value
        }
        func names(_ value: [String]) -> [String]? {
            value.contains { text($0) != nil } ? value : nil
        }
        func first<Value>(_ own: Value?, _ read: (BookMetadata) -> Value?) -> Value? {
            own ?? said.lazy.compactMap(read).first
        }
        func same(_ a: String?, _ b: String?) -> Bool { SeriesName.key(a) == SeriesName.key(b) }

        var merged = book
        merged.title = first(text(book.title)) { text($0.title) } ?? book.title
        merged.subtitle = first(text(book.subtitle)) { text($0.subtitle) }
        merged.authors = first(names(book.authors)) { names($0.authors) } ?? book.authors
        merged.narrators = first(names(book.narrators)) { names($0.narrators) } ?? book.narrators
        merged.series = first(text(book.series)) { text($0.series) }
        if let series = merged.series {
            merged.seriesNumber = first(text(book.seriesNumber)) {
                same($0.series, series) ? text($0.seriesNumber) : nil
            }
        }
        // Genres and their wording are taken together, from the first that has any.
        if book.genres.isEmpty, let source = said.first(where: { !$0.genres.isEmpty }) {
            merged.genres = source.genres
            merged.genreSource = source.genreSource
        }
        merged.year = first(book.year) { $0.year }
        merged.publisher = first(text(book.publisher)) { text($0.publisher) }
        merged.summary = first(text(book.summary)) { text($0.summary) }
        merged.language = first(text(book.language)) { text($0.language) }
        merged.isbn = first(text(book.isbn)) { text($0.isbn) }
        merged.asin = first(text(book.asin)) { text($0.asin) }
        return merged
    }
}

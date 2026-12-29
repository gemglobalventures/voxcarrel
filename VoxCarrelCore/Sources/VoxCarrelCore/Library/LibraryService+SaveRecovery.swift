import Foundation

/// The files of one book that a save, or a change of a file's role, is about to move: a line
/// of a record written before the first of them moves, and removed with it once the catalogue
/// is written or every file is back. One save can move the files of hundreds of books and
/// writes the catalogue once, at the end: cut short, those done so far would be nowhere the
/// catalogue knows.
///
/// Unlike the record of a merge or of an order of parts, one that is left refuses nothing: each
/// book is put right by itself, and one that cannot be is told of. The last line of a book is
/// the one that counts; one with no files says that nothing of it is to be put back.
struct MovedBook: Codable, Equatable {
    static let currentVersion = 1

    var version = MovedBook.currentVersion
    var bookId: Int64
    /// Every file of the book, those that stay too.
    var files: [File]
    /// Set by a second line for the book, once its files are being put back: what each was
    /// right before. Its tags can have been written since the first.
    var back: [FileStamp]?

    struct File: Codable, Equatable {
        /// Its place as the catalogue has it, the one it is given, what it was, and its tags.
        var file: PartsOrderIntent.File
        /// The number the disk knew it by, which tells files of one size and date apart.
        var number: UInt64?
    }
}

extension LibraryService {
    private static let saveRecordPrefix = "save-", saveRecordSuffix = ".jsonl"

    func saveRecordURL(_ token: String) -> URL {
        layout.hiddenFolder.appendingPathComponent(Self.saveRecordPrefix + token + Self.saveRecordSuffix, isDirectory: false)
    }

    /// The operations whose record is there, by their tokens.
    func saveRecordTokens() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: layout.hiddenFolder.path)) ?? []).sorted().compactMap {
            guard $0.hasPrefix(Self.saveRecordPrefix), $0.hasSuffix(Self.saveRecordSuffix) else { return nil }
            let token = String($0.dropFirst(Self.saveRecordPrefix.count).dropLast(Self.saveRecordSuffix.count))
            // Its undo folder is named by it, and is removed.
            return Self.isUndoFileName(token) ? token : nil
        }
    }

    func removeSaveRecord(_ token: String) {
        guard unlink(saveRecordURL(token).path) == 0 else { return }
        Self.forceToDisk(layout.hiddenFolder)
        _ = rmdir(layout.hiddenFolder.path)
    }

    // MARK: The record

    /// Notes the moves of a book before they are made.
    /// - Parameter states: For each file, its place among the parts before, and its cover
    ///   where that is to change.
    /// - Throws: When a file could not be read now, or the record not written.
    func recordMoves(
        of bookId: Int64, _ files: [WorkingFile], moves: [(index: Int, to: URL)], written: Set<Int>, token: String,
        states: [(part: PartPosition?, cover: CoverBefore?)]
    ) throws {
        let destinations = Dictionary(moves.map { ($0.index, $0.to) }, uniquingKeysWith: { first, _ in first })
        let moved = MovedBook(bookId: bookId, files: try files.enumerated().compactMap { index, file in
            guard let stamp = try Self.stampNow(file.url) else { return nil }
            let to = destinations[index] ?? file.url
            var record = PartsOrderIntent.File(from: recordPath(file.url), to: recordPath(to), stamp: stamp)
            if written.contains(index) {
                record.tags = file.before.map {
                    FileState(
                        pathAfter: to.path, metadataBefore: $0.metadata, part: states[index].part, trackBefore: file.trackBefore,
                        coverBefore: states[index].cover)
                }
            }
            return MovedBook.File(file: record, number: FileStamp.fileNumber(at: file.url))
        })
        try append(moved, token: token)
    }

    private func append(_ moved: MovedBook, token: String) throws {
        try FileManager.default.createDirectory(at: layout.hiddenFolder, withIntermediateDirectories: true)
        let url = saveRecordURL(token)
        let isNew = FileStamp.fileNumber(at: url) == nil
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o644)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        // Begun on a line of its own: the one before can have been cut short.
        try handle.write(contentsOf: Data("\n".utf8) + JSONEncoder().encode(moved))
        // On the disk before the files move: in that order where the volume can say so.
        if fcntl(descriptor, F_BARRIERFSYNC) != 0, fcntl(descriptor, F_FULLFSYNC) != 0, fsync(descriptor) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if isNew { Self.forceToDisk(layout.hiddenFolder) }
    }

    /// Notes that these books are in the catalogue as they are now, where the record has to stay
    /// for another: nothing of theirs is put back, whatever is done with them later.
    func settleInSaveRecord(_ ids: [Int64], token: String) {
        for id in ids { try? append(MovedBook(bookId: id, files: []), token: token) }
    }

    /// Notes what the files of each book are right before they are put back, so that one
    /// already back is known from one that is not. A book whose files are not all where they
    /// were taken is left as it was noted.
    func noteGoingBack(token: String) {
        for moved in readSaveRecord(token)?.books ?? [] where moved.back == nil && !moved.files.isEmpty {
            let stamps = moved.files.compactMap { try? Self.stampNow(recordURL($0.file.to)) }
            guard stamps.count == moved.files.count else { continue }
            var back = moved
            back.back = stamps
            try? append(back, token: token)
        }
    }

    func hasSaveRecord(_ token: String) -> Bool { FileStamp.fileNumber(at: saveRecordURL(token)) != nil }

    /// The last line of each book, in the order the books were first noted. A line that cannot
    /// be read was cut short, and its files had not moved.
    private func readSaveRecord(_ token: String) -> (books: [MovedBook], isNewer: Bool)? {
        struct Version: Decodable { var version: Int }
        guard let data = try? Data(contentsOf: saveRecordURL(token)) else { return nil }
        var order: [Int64] = []
        var books: [Int64: MovedBook] = [:]
        var isNewer = false
        for line in data.split(separator: UInt8(ascii: "\n")) {
            if let known = try? JSONDecoder().decode(Version.self, from: line), known.version > MovedBook.currentVersion { isNewer = true }
            guard let moved = try? JSONDecoder().decode(MovedBook.self, from: line) else { continue }
            if books.updateValue(moved, forKey: moved.bookId) == nil { order.append(moved.bookId) }
        }
        return (order.compactMap { books[$0] }, isNewer)
    }

    // MARK: Putting it right

    /// What came of putting back what saves that were cut short had moved.
    struct SaveRecovery: Equatable {
        /// How many books had files put back.
        var putBack = 0
        /// The titles of those that could not be yet: it is tried again.
        var waiting: [String] = []
        /// The titles of those whose files cannot be told from each other. Said once, as
        /// nothing more can be done about them here.
        var unsure: [String] = []
    }

    /// Puts back the files of every book that a save cut short had moved, with their tags as
    /// they were: the catalogue still says where they were. The launch check calls it, and
    /// every operation on files before it begins. A book the catalogue was written for stands.
    ///
    /// - Parameter tells: Whether what is returned is told to the owner. If not, a book whose
    ///   files cannot be told apart is kept for a time when it is.
    /// - Throws: Only when the catalogue cannot be read or written.
    @discardableResult
    func recoverInterruptedSaves(tells: Bool) throws -> SaveRecovery {
        var result = SaveRecovery()
        let tokens = saveRecordTokens()
        guard !tokens.isEmpty else { return result }
        struct Operation: Decodable {
            struct Book: Decodable { var bookId: Int64 }
            var token: String
            var books: [Book]
        }
        let recorded = Dictionary(
            try store.batches().compactMap { $0.snapshot.flatMap { try? JSONDecoder().decode(Operation.self, from: $0) } }
                .map { ($0.token, Set($0.books.map(\.bookId))) },
            uniquingKeysWith: { $0.union($1) })
        for token in tokens {
            guard let record = readSaveRecord(token), !record.isNewer else { continue }
            var isDone = true
            var settled: [Int64] = []
            // The last first, as a book can have been given a place another had left.
            for moved in record.books.reversed() where !moved.files.isEmpty && recorded[token]?.contains(moved.bookId) != true {
                let title = (try? store.book(id: moved.bookId))??.title ?? "A book"
                switch try putBackFiles(of: moved, token: token) {
                case .putBack:
                    result.putBack += 1
                    settled.append(moved.bookId)
                case .left: settled.append(moved.bookId)
                case .unsure where tells:
                    result.unsure.append(title)
                    settled.append(moved.bookId)
                case .notNow, .unsure:
                    isDone = false
                    result.waiting.append(title)
                }
            }
            guard isDone else {
                // Those are done with, whatever happens to them while the record stays for others.
                settleInSaveRecord(settled, token: token)
                continue
            }
            removeSaveRecord(token)
            if recorded[token] == nil { removeUndoData(token: token) }
        }
        return result
    }

    private enum PuttingBack { case putBack, left, notNow, unsure }

    private func putBackFiles(of moved: MovedBook, token: String) throws -> PuttingBack {
        let files = moved.files.map(\.file)
        let rows = try store.files(bookId: moved.bookId)
        // Changed since, or no longer in the library: the record is of another time.
        guard !files.isEmpty, Set(rows.map(\.path)).isSuperset(of: files.map(\.from)) else { return .left }
        guard moved.back.map({ $0.count == files.count }) ?? true else { return .left }
        // Not one this library could have written, as far as can be told: it is not acted on, and
        // not thrown away either.
        guard areOwn(files) else { return .notNow }
        let homes = files.map { recordURL($0.from) }, goals = files.map { recordURL($0.to) }
        do {
            guard let places = try placesNow(of: moved) else { return .unsure }
            for index in files.indices where places[index] == nil {
                // Out of reach is not gone.
                guard isTrulyMissing(homes[index]), isTrulyMissing(goals[index]) else { return .notNow }
            }
            let stamps = try places.map { try $0.flatMap(Self.stampNow) }
            let isAway = zip(homes, places).map { $1 != nil && $0.path != $1?.path }
            // The files this save wrote, and nobody else: those still where it put them, and
            // those that stayed while others went; or as they were noted before going back.
            let isOurs = files.indices.map { index -> Bool in
                guard let now = stamps[index], !now.isMoved(from: files[index].stamp) else { return false }
                if let back = moved.back { return now.isMoved(from: back[index]) }
                return isAway[index] || (files[index].from == files[index].to && isAway.contains(true))
            }
            if !isAway.contains(true), !isOurs.contains(true) { return .left }
            if moved.back == nil {
                var back = moved
                back.back = files.indices.map { isOurs[$0] ? stamps[$0] ?? files[$0].stamp : files[$0].stamp }
                try append(back, token: token)
            }
            try organiser.undo(
                zip(homes, places).compactMap { home, place in
                    place.flatMap { $0.path == home.path ? nil : MoveRecord(from: home.path, to: $0.path, wasCopy: false) }
                }, pruneRoot: layout.root)
            for (index, home) in homes.enumerated() where isOurs[index] {
                guard let tags = files[index].tags, !putBackKept(files[index], at: home, among: files, token: token) else { continue }
                try restoreTags(tags, at: home.path, token: token)
            }
        } catch {
            // Something else having the name counts too: it can be taken away, and the book is
            // told of until then.
            return .notNow
        }
        try keepListens(of: rows, files)
        return .putBack
    }

    /// Where each file of the book is: at its own name, at the one it was given, or under the
    /// temporary name it has on the way. Nil for one that is at none of them.
    ///
    /// Where no file is given the name another had, where it is mostly says which it is. Else
    /// each must be known by its size and date. Those change when tags are written, which is
    /// only begun once every file has moved.
    /// - Returns: Nil when they cannot be told.
    /// - Throws: When something there cannot be looked at now.
    private func placesNow(of moved: MovedBook) throws -> [URL?]? {
        let files = moved.files.map(\.file)
        let homes = files.map { recordURL($0.from) }, goals = files.map { recordURL($0.to) }
        var parked: [URL] = []
        for folder in Set((homes + goals).map { $0.deletingLastPathComponent() }) where try Self.stampNow(folder) != nil {
            parked += try FileManager.default.contentsOfDirectory(atPath: folder.path).filter(Self.isStrandedMove)
                .map { folder.appendingPathComponent($0, isDirectory: false) }
        }
        func isKnown(_ index: Int, at place: URL) throws -> Bool {
            guard let now = try Self.stampNow(place) else { return false }
            return now.isMoved(from: files[index].stamp) || moved.back.map { now.isMoved(from: $0[index]) } == true
        }
        func find(_ index: Int, among places: [URL]) throws -> URL? {
            var seen = Set<String>()
            let same = try places.filter { try seen.insert($0.path).inserted && isKnown(index, at: $0) }
            guard same.count > 1 else { return same.first }
            let numbered = same.filter { FileStamp.fileNumber(at: $0) == moved.files[index].number }
            return numbered.count == 1 ? numbered[0] : nil
        }

        let movesOn = files.indices.filter { files[$0].from != files[$0].to }
        guard !Set(movesOn.map { files[$0].to }).isDisjoint(with: files.map(\.from)) else {
            var places: [URL?] = []
            for index in files.indices {
                if let found = try find(index, among: [homes[index], goals[index]] + parked) {
                    places.append(found)
                } else if try Self.stampNow(goals[index]) != nil {
                    // Both are there and it could be either: it is not guessed at. If neither is
                    // known, its tags were written where it was put, and another has its name.
                    if homes[index] != goals[index], try isKnown(index, at: homes[index]) { return nil }
                    places.append(goals[index])
                } else {
                    places.append(try Self.stampNow(homes[index]) == nil ? nil : homes[index])
                }
            }
            return Set(places.compactMap { $0?.path }).count == places.count(where: { $0 != nil }) ? places : nil
        }
        let found = try files.indices.map { try find($0, among: [homes[$0], goals[$0]] + parked) }
        if !found.contains(nil), Set(found.compactMap { $0?.path }).count == files.count { return found }
        // Tags were written, so all of them have moved: on, or back.
        let all = moved.back == nil ? goals : homes
        guard try all.allSatisfy({ try Self.stampNow($0) != nil }), zip(found, all).allSatisfy({ $0 == nil || $0?.path == $1.path })
        else {
            // None there to be seen: gone, or out of reach.
            let isEmpty = try (homes + goals).allSatisfy { try Self.stampNow($0) == nil }
            return isEmpty ? files.map { _ in nil } : nil
        }
        return all
    }

    // MARK: An Undo that was cut short

    /// Finishes an Undo that stopped after files had begun to go back and before the catalogue
    /// was written. Where parts of a book took each other's names nothing would look missing,
    /// and the rows would be on the wrong parts.
    /// - Returns: The label of what is undone now; nil when none was cut short.
    func finishInterruptedUndo() throws -> String? {
        guard let token = try store.lastBatch()?.snapshot.flatMap({ OperationSnapshot.usable(from: $0)?.token }) else { return nil }
        let isBegun = ["moved-back", "moved-back.begun"].contains {
            FileStamp(fileAt: undoFolder(token).appendingPathComponent($0, isDirectory: false)) != nil
        }
        return isBegun ? try undoLast() : nil
    }
}

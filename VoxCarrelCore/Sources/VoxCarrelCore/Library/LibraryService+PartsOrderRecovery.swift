import Foundation

/// The record of an order of parts in progress: written before the first file takes another's
/// name, and removed once the catalogue is written or every file is back. Without it an order
/// cut short would leave the rows on the wrong parts, with nothing that looks missing.
struct PartsOrderIntent: Codable, Equatable {
    static let currentVersion = 1
    static let fileName = "parts-order.json"

    /// One file of the book.
    struct File: Codable, Equatable {
        /// Its place as the catalogue has it, and the one it is given: relative to the library.
        var from: String
        var to: String
        /// What it was before anything was touched.
        var stamp: FileStamp
        /// Its content print, which the writing of tags leaves as it is. Nil where it is not
        /// known, or none can be worked out.
        var print: String?
        /// What gives it its tags back; nil for a file whose tags are not written.
        var tags: FileState?
    }

    var version = PartsOrderIntent.currentVersion
    /// The operation's: the one the journal has, with this book in it, once the catalogue is
    /// written.
    var token: String
    var bookId: Int64
    var files: [File]
}

/// What putting right an order of parts that was cut short came to.
public struct PartsOrderRecovery: Equatable, Sendable {
    /// The title of the book, when its files are all as they were before. Said once.
    public var putBack: String?
    /// The files that stopped it, each where it is now. None was moved.
    public var unresolved: [URL] = []
    /// Why the book could not be put right, as a sentence. While this is set the record is
    /// kept, and operations are refused.
    public var problem: String?
}

/// A stage of putting parts in order, for tests (`LibraryService.partsOrderCheckpoint`).
enum PartsOrderCheckpoint: Equatable {
    /// The record is written; no file has been touched.
    case recorded
    /// Every file has its new name; no tags have been written.
    case moved
    /// This many files have had their tags written.
    case tagged(Int)
    /// Every file is done; the catalogue is not written.
    case written
    /// The catalogue is written; the record is still there.
    case committed
}

extension LibraryService {
    var partsOrderIntentURL: URL { layout.hiddenFolder.appendingPathComponent(PartsOrderIntent.fileName) }

    /// True while the record of an interrupted order of parts is there: files may be at each
    /// other's names, and every operation that changes the library is refused until
    /// `recoverInterruptedPartsOrder` (or the launch check, which calls it) has put things right.
    public var hasInterruptedPartsOrder: Bool {
        var info = stat()
        return lstat(partsOrderIntentURL.path, &info) == 0
    }

    // MARK: The record

    /// The record of an order that is about to be made of `files`.
    /// - Parameter states: For each file, its place among the parts before, and its cover
    ///   where that is to change: what undo needs besides its tags.
    /// - Throws: When a file could not be read now.
    func partsOrderIntent(
        of bookId: Int64, _ files: [WorkingFile], moves: [(index: Int, to: URL)], written: Set<Int>, token: String,
        states: [(part: PartPosition?, cover: CoverBefore?)]
    ) throws -> PartsOrderIntent {
        let destinations = Dictionary(moves.map { ($0.index, $0.to) }, uniquingKeysWith: { first, _ in first })
        let stamps = try files.map { try Self.stampNow($0.url) }
        return PartsOrderIntent(token: token, bookId: bookId, files: try files.enumerated().compactMap { index, file in
            guard let stamp = stamps[index] else { return nil }
            let to = destinations[index] ?? file.url
            var record = PartsOrderIntent.File(from: recordPath(file.url), to: recordPath(to), stamp: stamp)
            // Read only where it is needed: its size and date will not tell a file once its tags
            // are written, nor one from another that has the same.
            record.print = file.contentPrint
            if (file.contentPrint ?? "").isEmpty, file.role == .audio,
               written.contains(index) || stamps.filter({ $0 == stamp }).count > 1 {
                record.print = try ContentPrint.ofAudio(file.url, as: file.format)
            }
            guard written.contains(index) else { return record }
            record.tags = file.before.map {
                FileState(
                    pathAfter: to.path, metadataBefore: $0.metadata, part: states[index].part, trackBefore: file.trackBefore,
                    coverBefore: states[index].cover)
            }
            return record
        })
    }

    func writePartsOrderIntent(_ intent: PartsOrderIntent) throws {
        try writeIntent(try JSONEncoder().encode(intent), named: PartsOrderIntent.fileName)
    }

    func removePartsOrderIntent() {
        removeIntent(named: PartsOrderIntent.fileName)
    }

    /// The record, or nil when it cannot be read or was written by a newer version.
    func readPartsOrderIntent() -> PartsOrderIntent? {
        guard let data = try? Data(contentsOf: partsOrderIntentURL),
              let intent = try? JSONDecoder().decode(PartsOrderIntent.self, from: data),
              intent.version <= PartsOrderIntent.currentVersion, Self.isUndoFileName(intent.token)
        else { return nil }
        return intent
    }

    /// Whether a transfer that failed left files elsewhere than where they were.
    static func leftFilesOut(_ error: Error) -> Bool {
        if case OrganiserError.rollbackIncomplete = error { return true }
        return false
    }

    // MARK: Putting it right

    /// Puts right an order of parts that was cut short by a crash, a loss of power or a drive
    /// that went. To be called when a library is opened, before anything else is done with it;
    /// the launch check (`reconcile`) calls it. Does nothing when none was interrupted.
    ///
    /// When the catalogue had been written the order stands, and only its record is removed.
    /// Otherwise every file goes back to where the catalogue has it, with its tags as they
    /// were, but only where each file is known for certain (`partsNow`). Where that is not so
    /// nothing is moved: the record is kept, `problem` names the book and says what to do, and
    /// every operation that changes the library throws `LibraryError.partsOrderInterrupted`
    /// until a later call succeeds or it is given up (`discardInterruptedPartsOrder`).
    ///
    /// Can itself be cut short: the next call goes on from there.
    /// - Throws: Only when the catalogue cannot be read or written.
    @discardableResult
    public func recoverInterruptedPartsOrder() throws -> PartsOrderRecovery {
        guard hasInterruptedPartsOrder else { return PartsOrderRecovery() }
        guard let intent = readPartsOrderIntent() else {
            return PartsOrderRecovery(
                problem: "Putting the parts of a book in order was interrupted, and the record of it cannot be read "
                    + "(\(partsOrderIntentURL.path))")
        }
        struct Operation: Decodable {
            struct Book: Decodable { var bookId: Int64 }
            var token: String
            var books: [Book]
        }
        let recorded = try store.batches()
            .compactMap { $0.snapshot.flatMap { try? JSONDecoder().decode(Operation.self, from: $0) } }
            .first { $0.token == intent.token }
        // A book that has left the library has no rows to be put right.
        guard let book = try store.book(id: intent.bookId), recorded?.books.contains(where: { $0.bookId == intent.bookId }) != true
        else {
            removePartsOrderIntent()
            return PartsOrderRecovery()
        }
        let title = book.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let began = "Putting the parts of \(title.isEmpty ? "a book" : "\"\(title)\"") in order was interrupted, and "
        let rows = try store.files(bookId: intent.bookId)
        let homes = intent.files.map { recordURL($0.from) }
        func stopped(_ reason: String, _ files: [URL]) -> PartsOrderRecovery {
            PartsOrderRecovery(unresolved: files, problem: began + reason)
        }

        guard areOwn(intent.files) else { return stopped(Self.notOwn(partsOrderIntentURL), []) }
        let places: [URL]
        do {
            let now = try partsNow(intent.files)
            guard Set(rows.map(\.path)).isSuperset(of: intent.files.map(\.from)), let found = now.places else {
                return stopped(Self.partsNotKnown(intent.files, lost: now.lost), now.files)
            }
            places = found
        } catch {
            return stopped("its files could not be put back yet: \(Self.describe(error))", homes)
        }
        do {
            let moves = zip(homes, places).filter { $0.path != $1.path }.map {
                MoveRecord(from: $0.path, to: $1.path, wasCopy: false)
            }
            try organiser.undo(moves, pruneRoot: layout.root)
        } catch {
            return stopped("its files could not be put back yet: \(Self.describe(error))", places)
        }
        for (file, home) in zip(intent.files, homes) {
            guard let tags = file.tags else { continue }
            do {
                // One that was not written is as it was.
                guard let now = try Self.stampNow(home), !now.isMoved(from: file.stamp) else { continue }
                if !putBackKept(file, at: home, among: intent.files, token: intent.token) {
                    try restoreTags(tags, at: home.path, token: intent.token)
                }
            } catch {
                return stopped("\"\(home.lastPathComponent)\" could not be given its earlier tags back yet: \(Self.describe(error))", [home])
            }
        }
        try keepListens(of: rows, intent.files)
        removePartsOrderIntent()
        // Other books of the same save can have been written.
        if recorded == nil, !hasSaveRecord(intent.token) { removeUndoData(token: intent.token) }
        return PartsOrderRecovery(putBack: title)
    }

    /// Where each of these files is now: at its own name, at the one it was given, or beside
    /// either under the temporary name it has on the way. A file is known by its size and date,
    /// and, where they do not tell, by its content print. `places` is nil unless each is known
    /// for certain, at a place of its own.
    /// - Returns: Also the files that are at no place (`lost`), and what is at the places.
    /// - Throws: When something there cannot be looked at now.
    private func partsNow(
        _ files: [PartsOrderIntent.File]
    ) throws -> (places: [URL]?, lost: [PartsOrderIntent.File], files: [URL]) {
        var mayHold: [URL: Set<Int>] = [:]
        for (index, file) in files.enumerated() {
            for path in [file.from, file.to] { mayHold[recordURL(path), default: []].insert(index) }
        }
        for folder in Set(mayHold.keys.map { $0.deletingLastPathComponent() }) where try Self.stampNow(folder) != nil {
            for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where Self.isStrandedMove(name) {
                mayHold[folder.appendingPathComponent(name, isDirectory: false)] = Set(files.indices)
            }
        }

        var possible = [Set<String>](repeating: [], count: files.count)
        var there: [URL] = []
        for (place, candidates) in mayHold.sorted(by: { $0.key.path < $1.key.path }) {
            guard let stamp = try Self.stampNow(place) else { continue }
            there.append(place)
            var found = candidates.filter { stamp.isMoved(from: files[$0].stamp) }
            if found.count != 1 {
                // Files of one size and date, or one whose tags were written since.
                var prints: [FileFormat: String?] = [:]
                let bySound = try candidates.filter { index in
                    guard let known = files[index].print, !known.isEmpty,
                          let format = FileFormat(url: recordURL(files[index].from)), format.defaultRole == .audio
                    else { return false }
                    if prints[format] == nil { prints[format] = .some(try ContentPrint.ofAudio(place, as: format)) }
                    return prints[format] == .some(known)
                }
                if found.isEmpty { found = bySound } else if !found.isDisjoint(with: bySound) { found.formIntersection(bySound) }
            }
            for index in found { possible[index].insert(place.path) }
        }
        let settled = Self.onePlaceEach(possible).map { $0.map { URL(fileURLWithPath: $0, isDirectory: false) } }
        let places = settled.compactMap { $0 }
        return (places.count == files.count ? places : nil, files.indices.filter { possible[$0].isEmpty }.map { files[$0] }, there)
    }

    /// Why nothing was moved, and what to do about it.
    private static func partsNotKnown(_ files: [PartsOrderIntent.File], lost: [PartsOrderIntent.File]) -> String {
        func names(_ files: [PartsOrderIntent.File]) -> String {
            let shown = files.prefix(6).map { "\"\(($0.from as NSString).lastPathComponent)\"" }.joined(separator: ", ")
            return files.count > 6 ? "\(shown) and \(files.count - 6) more" : shown
        }
        let cause = lost.isEmpty
            ? "it cannot be told for certain which of its files is which"
            : "not every file of it is there as it was (\(names(lost)))"
        return cause + ", so no file was moved this time. Some can be at each other's names. Play them, and in the Finder give "
            + "each part the name of its place in the book. The library has these names: \(names(files)). "
            + "\(hiddenNamesNote) Then click Stop Trying"
    }

    /// Of files left under the name they have on the way.
    static let hiddenNamesNote =
        "A file with a temporary name is hidden in the Finder: press ⌘⇧. (Command-Shift-full stop) there to show hidden files."

    /// Puts a file back byte for byte, where the operation had kept it whole: it is known by
    /// its size and date, if no other file of the book had the same.
    /// - Returns: False when there is none, or it could not take the file's place.
    func putBackKept(
        _ file: PartsOrderIntent.File, at home: URL, among files: [PartsOrderIntent.File], token: String
    ) -> Bool {
        guard files.filter({ $0.stamp == file.stamp }).count == 1 else { return false }
        let folder = undoFolder(token)
        let kept = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".orig") && isKept($0, token: token) }.map { folder.appendingPathComponent($0, isDirectory: false) }
            .filter { FileStamp(fileAt: $0) == file.stamp }
        return kept.count == 1 && putKeptFile(kept[0], inPlaceOf: home, before: file.stamp)
    }

    /// Tags are no sound: what a listen found goes over to a file that got its own back.
    func keepListens(of rows: [BookFile], _ files: [PartsOrderIntent.File]) throws {
        var rewrites: [Int64: FileRewrite] = [:]
        let byPath = Dictionary(rows.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        for file in files where file.tags != nil {
            guard let row = byPath[file.from], let id = row.id, row.checked?.listen != nil,
                  let now = QuickFileStamp(of: recordURL(file.from)), now != QuickFileStamp(file.stamp)
            else { continue }
            rewrites[id] = FileRewrite(before: QuickFileStamp(file.stamp), after: now)
        }
        try store.changeChecked(ofFiles: Array(rewrites.keys)) { id, checked in
            guard let rewrite = rewrites[id], let listen = checked?.listen else { return }
            checked?.listen = listen.carried(over: rewrite)
        }
    }

    /// Gives up on putting right an order of parts that was cut short: for when the owner has
    /// given the files their names by hand, or would sooner do that than leave the library
    /// refusing every change. Removes the record. No file is touched, and the catalogue is
    /// left as it is.
    /// - Throws: `LibraryError.partsOrderInterrupted` when the record could not be removed.
    public func discardInterruptedPartsOrder() throws {
        guard hasInterruptedPartsOrder else { return }
        removePartsOrderIntent()
        if hasInterruptedPartsOrder { throw LibraryError.partsOrderInterrupted }
    }
}

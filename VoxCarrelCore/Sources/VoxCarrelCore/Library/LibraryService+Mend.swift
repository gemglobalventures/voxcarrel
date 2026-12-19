import BookMend
import Foundation

/// One way of mending an audio file.
public enum AudioMendKind: String, Codable, Sendable, CaseIterable {
    /// Damaged sound is replaced with silence of the same length.
    case silence
    /// The index is moved to the front of the file.
    case index
    /// The length the file states is made the length of its sound.
    case length
    /// The chapter lists are written again from one tidied list.
    case chapters

    fileprivate var mend: Mend {
        switch self {
        case .silence: .silence
        case .index: .index
        case .length: .length
        case .chapters: .chapters
        }
    }

    /// The mend that puts this fault right; nil for one that none of these does.
    fileprivate init?(_ fault: Fault) {
        switch fault {
        case .soundDamaged: self = .silence
        case .indexAtEnd: self = .index
        case .wrongLength: self = .length
        case .chaptersDisagree, .chaptersBroken: self = .chapters
        default: return nil
        }
    }
}

/// What mending files came to. Each file is named by its row as it is afterwards.
public struct MendReport: Sendable {
    /// The files that were changed, each with what was mended in it.
    public var mended: [(fileId: Int64, kinds: [AudioMendKind])] = []
    /// What was not mended, each with why. A file can be here and in `mended` too, and
    /// be here more than once, for different faults.
    public var refused: [(fileId: Int64, reason: String)] = []
    /// True when it was stopped before every file had been dealt with. What had been
    /// mended by then stays mended.
    public var stopped = false

    public init() {}
}

/// Why a file was not mended, where it is not BookMend that says so.
public enum MendReason {
    public static let listenFirst = "Listen through it first."
    public static let keptOutside = "This book is kept where its files are, so it is reported and not changed."
    public static let soundNow = "It was listened to again, and no damage was found."
    public static let notHandled = "It is not a kind of audio file that can be mended."
    public static let keepsChanging = "It was changed while it was being mended."
}

/// How BookMend is asked to mend a file: which mends, the listen that silence rests on,
/// and where what undoes the mend is written.
typealias AudioMender = (_ url: URL, _ only: Set<Mend>, _ listen: ListenResult?, _ undoFile: URL) throws -> MendOutcome

/// One book while files of it are mended.
private struct MendingBook {
    let id: Int64
    let book: Book
    let storedCoverBefore: String?
    /// Its rows as they are in the catalogue, and as they will be once it is written.
    var rows: [BookFile]
    var newRows: [BookFile]
    /// What undoes each mend made, by the file's place among `rows`.
    var states: [(index: Int, state: AudioMendState)] = []
    var lengthWasSet = false

    /// Notes that a file was mended, and that nothing is known of it yet: it is still to be
    /// checked, and where its sound was changed its print to be worked out
    /// (`fillInContentPrints`). The print it had is kept among its earlier ones.
    mutating func noteChanged(_ index: Int, at url: URL, undoFile: String, silenced: Bool) {
        let print = rows[index].contentPrint
        states.append((index, AudioMendState(path: url.path, undoFile: undoFile, printBefore: print)))
        newRows[index].checked = nil
        if silenced, let print, !print.isEmpty {
            newRows[index].replacePrint(with: "")
            newRows[index].contentPrint = nil
        }
    }
}

/// What is known of the damage in a file that is to be mended with silence.
private enum DamageHeard {
    /// The listen it rests on, whose stamp the file must still have, and what was found.
    case found(FileListen, ListenResult)
    case none
    case refused(String)
    case stopped
}

extension LibraryService {
    static let mendWithBookMend: AudioMender = { try Mender.mend($0, only: $1, listen: $2, undoFile: $3) }

    // MARK: Mending

    /// Mends audio files (`Mender`), each with those of `kinds` it has need of. Undoable as
    /// one operation: undo puts each file back byte for byte.
    ///
    /// A file is replaced only once its mended copy has passed BookMend's checks and what
    /// undoes the mend has been shown to give the file back, and is on the disk, among the
    /// operation's undo data. Nothing is left beside the book.
    ///
    /// Silence rests on a listen of the very file there is now (`FileListen.result(for:)`).
    /// Where damage was found but the file has changed since, or had more damage than is
    /// kept, it is listened to again first, and that listen is recorded and used. Right
    /// before BookMend is called the file is compared with the listen once more.
    ///
    /// A file that is refused is named in the answer with why, and the others go on. An
    /// error ends the call: the files mended before it are put back, nothing is recorded
    /// for undo, and it is thrown. Where one cannot be put back (its drive went away),
    /// it is recorded as mended, so that Undo can put it back later, and
    /// `LibraryError.rollbackIncomplete` names it.
    ///
    /// Blocks while it works.
    ///
    /// - Parameters:
    ///   - progress: Called with how much has been done, from 0 to 1.
    ///   - isCancelled: Asked before each file, and all through a listen. Once true the
    ///     call ends, and what has been mended is recorded.
    @discardableResult
    public func mendAudio(
        fileIds: [Int64], kinds: Set<AudioMendKind>, progress: (Double) -> Void = { _ in },
        isCancelled: () -> Bool = { false }
    ) throws -> MendReport {
        try refuseWhileLayoutChangeIsInterrupted()
        var report = MendReport()
        // The files of each book together, in the order asked for.
        var chosen: [(bookId: Int64, files: [(id: Int64, size: Int64)])] = []
        var places: [Int64: Int] = [:]
        var seen = Set<Int64>()
        for id in fileIds where seen.insert(id).inserted {
            guard let file = try store.file(id: id), let bookId = file.bookId else { throw LibraryError.fileNotFound(id) }
            let place = places[bookId] ?? chosen.count
            if place == chosen.count {
                places[bookId] = place
                chosen.append((bookId, []))
            }
            chosen[place].files.append((id, QuickFileStamp(of: store.url(for: file))?.size ?? 0))
        }
        let total = Double(max(1, chosen.reduce(0) { $0 + $1.files.reduce(0) { $0 + $1.size } }))
        var before = 0.0

        let token = PendingOperation().token
        var works: [MendingBook] = []
        do {
            books: for (bookId, files) in chosen {
                guard let book = try store.book(id: bookId) else { throw LibraryError.bookNotFound(bookId) }
                guard !book.keptOutside else {
                    report.refused += files.map { ($0.id, MendReason.keptOutside) }
                    before += files.reduce(0) { $0 + Double($1.size) / total }
                    progress(min(1, before))
                    continue
                }
                let rows = try store.files(bookId: bookId)
                let indices = Dictionary(uniqueKeysWithValues: rows.enumerated().compactMap { index, row in row.id.map { ($0, index) } })
                // Before any file is touched, so that a failure here changes nothing.
                works.append(
                    MendingBook(
                        id: bookId, book: book, storedCoverBefore: try saveStoredCoverForUndo(bookId: bookId, token: token),
                        rows: rows, newRows: rows))
                for file in files {
                    if isCancelled() { report.stopped = true }
                    if report.stopped { break books }
                    guard let index = indices[file.id] else { throw LibraryError.fileNotFound(file.id) }
                    let share = Double(file.size) / total
                    try mend(
                        index, of: &works[works.count - 1], kinds: kinds, token: token, report: &report,
                        progress: { progress(min(1, before + $0 * share)) }, isCancelled: isCancelled)
                    guard !report.stopped else { break books }
                    before += share
                    progress(min(1, before))
                }
            }
        } catch {
            try takeBack(works, token: token, after: Self.plainMendError(error))
        }

        works.removeAll { $0.states.isEmpty }
        guard !works.isEmpty else {
            removeUndoData(token: token)
            return report
        }
        for index in works.indices { settlePartsAfterMend(of: &works[index]) }
        try commitMends(works, token: token)
        nameByNewRows(&report, of: works)
        return report
    }

    /// Mends one file of a book, and notes in `work` what its row is then and what undoes it.
    private func mend(
        _ index: Int, of work: inout MendingBook, kinds: Set<AudioMendKind>, token: String, report: inout MendReport,
        progress: (Double) -> Void, isCancelled: () -> Bool
    ) throws {
        let row = work.rows[index]
        guard let id = row.id else { return }
        let url = store.url(for: row)
        guard row.role == .audio, Self.isChecked(row) else {
            report.refused.append((id, MendReason.notHandled))
            return
        }
        guard QuickFileStamp(of: url) != nil else {
            report.refused.append((id, ListenText.away))
            return
        }
        try FileManager.default.createDirectory(at: undoFolder(token), withIntermediateDirectories: true)
        let undoName = "\(id).bookmend-undo.json"
        let undoFile = undoFolder(token).appendingPathComponent(undoName)

        var wanted = kinds
        var made: (outcome: MendOutcome, rewrite: FileRewrite?)?
        var attempts = 0
        while made == nil {
            var heard: (listen: FileListen, result: ListenResult)?
            if wanted.contains(.silence) {
                switch try damage(in: index, of: &work, progress: progress, isCancelled: isCancelled) {
                case .found(let listen, let result): heard = (listen, result)
                case .none: wanted.remove(.silence)
                case .refused(let reason):
                    report.refused.append((id, reason))
                    wanted.remove(.silence)
                case .stopped:
                    report.stopped = true
                    return
                }
            }
            guard !wanted.isEmpty else { return }
            let only = Set(wanted.map(\.mend))
            do {
                let noted = try FileRewrite.noting(url) { () -> MendOutcome? in
                    // The damaged pieces are places in the file listened to, and in no other.
                    if let heard, !heard.listen.describes(fileAt: url) { return nil }
                    return try audioMender(url, only, heard?.result, undoFile)
                }
                made = noted.value.map { ($0, noted.rewrite) }
            } catch SafeUpdateError.swapUncertain(let place, let reason) {
                // The mended file is whole, but under another name, and nothing is at its own.
                work.noteChanged(index, at: url, undoFile: undoName, silenced: heard != nil)
                throw SafeUpdateError.swapUncertain(place, reason: reason)
            }
            attempts += 1
            if made == nil, attempts == 3 {
                report.refused.append((id, MendReason.keepsChanging))
                wanted.remove(.silence)
            }
        }
        guard let made else { return }
        report.refused += made.outcome.refused.map { fault, why in
            (id, fault == .soundDamaged ? AudioFaults.plainRefusal(why) : why)
        }
        // With no record of how to undo it, nothing was changed.
        guard made.outcome.undo != nil else { return }
        let mended = Set(made.outcome.mended.compactMap { AudioMendKind($0) })
        // Noted before anything else is asked of the file: whatever fails from here on,
        // it is known to be mended.
        work.noteChanged(index, at: url, undoFile: undoName, silenced: mended.contains(.silence))
        report.mended.append((id, AudioMendKind.allCases.filter(mended.contains)))
        if mended.contains(.length) { work.lengthWasSet = true }
        guard let rewrite = made.rewrite else { throw CocoaError(.fileReadUnknown) }
        try noteMended(index, of: &work, silenced: mended.contains(.silence), rewrite: rewrite)
    }

    /// What a mend with silence of one file rests on: the listen that is kept, where it
    /// holds for the file as it is, or one made now where damage was found and it does not.
    private func damage(
        in index: Int, of work: inout MendingBook, progress: (Double) -> Void, isCancelled: () -> Bool
    ) throws -> DamageHeard {
        let row = work.rows[index]
        let url = store.url(for: row)
        guard let kept = row.checked?.listen else { return .refused(MendReason.listenFirst) }
        guard kept.hasDamage else { return .none }
        if let why = kept.silenceRefused, kept.describes(fileAt: url) { return .refused(why) }
        if let result = kept.result(for: url) { return .found(kept, result) }

        guard let stamp = QuickFileStamp(of: url) else { return .refused(ListenText.away) }
        let result: ListenResult
        let listen: FileListen
        do {
            result = try listening.listen(url, .full, progress, isCancelled)
            guard result.completed else { return .stopped }
            guard result.listened else { return .refused(ListenText.notHandled) }
            let refused = result.damagedPackets.isEmpty ? nil : try whySilenceIsRefused(url, result)
            listen = FileListen(result, stamp: stamp, silenceRefused: refused)
        } catch {
            guard !Self.isReadFailure(error), let why = Self.whyNotListened(error) else { throw error }
            return .refused(why)
        }
        guard try keep(listen, of: row, inBook: work.id) != nil else { return .refused(ListenText.changed) }
        work.rows[index].checked = .keeping(listen, with: row.checked)
        work.newRows[index].checked = work.rows[index].checked
        guard listen.hasDamage else { return .refused(MendReason.soundNow) }
        if let why = listen.silenceRefused { return .refused(why) }
        return .found(listen, result)
    }

    /// Brings a mended file's row up to date: its print, where its sound changed, and what
    /// is still wrong with it, by asking the quick check again.
    private func noteMended(_ index: Int, of work: inout MendingBook, silenced: Bool, rewrite: FileRewrite) throws {
        var row = work.rows[index]
        let url = store.url(for: row)
        let known = row.checked
        if silenced, let old = row.contentPrint, !old.isEmpty, let print = try ContentPrint.ofAudio(url), print != old {
            row.replacePrint(with: print)
        }
        let alone = work.rows.filter { $0.role == .audio }.count == 1
        var checked = FileChecked(
            size: rewrite.after.size, modified: rewrite.after.modified,
            findings: try checkAudio(url, alone, row.contentPrint, metadataIO), audioChecks: FileChecked.currentAudioChecks)
        // What comparing the book's files found stays until they are compared again.
        checked.setParts(known?.findings.filter { $0.fault.isFoundAcrossParts } ?? [], key: known?.partsKey)
        checked.listen = known?.listen.map { $0.afterMend(silenced: silenced, rewrite) }
        row.checked = checked
        work.newRows[index] = row
    }

    /// Compares the files of a book as its parts where that is called for, as Check Files
    /// does (`settleParts`): its files are not what they were. Where they cannot be
    /// compared now, the next Check Files does it.
    private func settlePartsAfterMend(of work: inout MendingBook) {
        let audio = work.newRows.filter { $0.role == .audio }
        var known: [Int64: FileChecked] = [:]
        for file in audio {
            guard let id = file.id, let checked = file.checked, checked.audioChecks == FileChecked.currentAudioChecks,
                  checked.describes(fileAt: store.url(for: file))
            else { return }
            known[id] = checked
        }
        guard let settled = try? settleParts(of: audio, known: known, again: false, willRead: { _ in }) else { return }
        for index in work.newRows.indices {
            if let id = work.newRows[index].id, let checked = settled[id] { work.newRows[index].checked = checked }
        }
    }

    /// Records the mends as one operation.
    private func commitMends(_ works: [MendingBook], token: String) throws {
        var operation = PendingOperation()
        operation.token = token
        for work in works {
            var updated = work.book
            // Nothing else would put it right: a save keeps the recorded length.
            if work.lengthWasSet, let total = measuredLength(of: work.newRows) { updated.durationSeconds = total }
            operation.add(
                .init(book: updated, files: work.newRows),
                snapshot: BookSnapshot(
                    bookId: work.id, bookBefore: work.book, filesBefore: work.rows, fileStates: [],
                    storedCoverBefore: work.storedCoverBefore, audioMends: work.states.map(\.state)),
                storedCover: .keep, records: [])
        }
        let count = works.reduce(0) { $0 + $1.states.count }
        _ = try commit(operation, label: count == 1 ? "Mend 1 file" : "Mend \(count) files")
    }

    /// Puts back the files mended before `error` ended the call, the last first, and throws
    /// it. Those that cannot be put back now are recorded as the mended files they are.
    private func takeBack(_ works: [MendingBook], token: String, after error: Error) throws -> Never {
        var left: [MendingBook] = []
        var stranded: [String] = []
        for var work in works.reversed() {
            work.states.removeAll { index, state in
                guard undoMend(state, token: token) else { return false }
                work.newRows[index] = work.rows[index]
                return true
            }
            guard !work.states.isEmpty else { continue }
            stranded += work.states.map { "\($0.state.path) (mended, and Undo can put it back)" }
            left.append(work)
        }
        guard !left.isEmpty else {
            removeUndoData(token: token)
            throw error
        }
        if case SafeUpdateError.swapUncertain(let place, _) = error {
            stranded.insert("\(place) (the mended file, which could not be given its name)", at: 0)
        }
        try commitMends(left.reversed(), token: token)
        throw LibraryError.rollbackIncomplete(cause: Self.describe(error), stranded: stranded)
    }

    /// Names the files of a report by the rows the commit gave them: it deletes a book's
    /// rows and writes them afresh. The mends are recorded by now, so nothing here fails them.
    private func nameByNewRows(_ report: inout MendReport, of works: [MendingBook]) {
        var now: [Int64: Int64] = [:]
        for work in works {
            let ids = Dictionary(
                ((try? store.files(bookId: work.id)) ?? []).map { ($0.path, $0.id) }, uniquingKeysWith: { first, _ in first })
            for row in work.rows { if let id = row.id, let new = ids[row.path] ?? nil { now[id] = new } }
        }
        for index in report.mended.indices { report.mended[index].fileId = now[report.mended[index].fileId] ?? report.mended[index].fileId }
        for index in report.refused.indices { report.refused[index].fileId = now[report.refused[index].fileId] ?? report.refused[index].fileId }
    }

    // MARK: Undoing a mend

    /// Puts one mended file back as it was, byte for byte, or leaves it exactly as it is.
    /// - Returns: True when the file is as it was before the mend. False when it has changed
    ///   since, is not there, or cannot be shown to come back as it was.
    func undoMend(_ state: AudioMendState, token: String) -> Bool {
        guard let record = mendRecord(state, token: token) else { return false }
        do {
            try Undo.revert(URL(fileURLWithPath: state.path), with: record)
            return true
        } catch UndoError.mendNeverFinished {
            // Already as it was: an undo that was cut short, or a mend that was.
            return true
        } catch {
            return false
        }
    }

    /// What undoes a mend, as BookMend wrote it. Only a file in the operation's own undo
    /// folder is read, whatever the snapshot says.
    private func mendRecord(_ state: AudioMendState, token: String) -> UndoRecord? {
        let name = state.undoFile
        guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return nil }
        let url = undoFolder(token).appendingPathComponent(name)
        // Not one a link leads to.
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, let data = try? Data(contentsOf: url)
        else { return nil }
        return try? JSONDecoder().decode(UndoRecord.self, from: data)
    }

    // MARK: Edits after a mend

    /// The books the journal still holds a mend of, worked out once for each operation
    /// (`token` is its own): what is written into their files must be undone to the last
    /// byte, or the mend cannot be undone after it. A book that a mended one was merged
    /// into has its files, and counts too.
    func booksWithMends(for token: String) -> Set<Int64> {
        if let known = mendedBooks, known.token == token { return known.books }
        mendLookups += 1
        var books = Set<Int64>()
        for data in (try? store.snapshotsSinceFirstMend()) ?? [] {
            guard let snapshot = OperationSnapshot.usable(from: data) else { continue }
            for book in snapshot.books where !book.audioMends.isEmpty { books.insert(book.bookId) }
            if let removed = snapshot.merge?.removed, let kept = snapshot.books.first?.bookId,
               removed.contains(where: { $0.book.id.map(books.contains) ?? false }) {
                books.insert(kept)
            }
        }
        mendedBooks = (token, books)
        return books
    }

    // MARK: Errors

    /// An error of BookMend's as the one VoxCarrel has for it, which can be said in plain
    /// words. One that is not BookMend's is left as it is.
    static func plainMendError(_ error: Error) -> Error {
        switch error {
        case let error as SafeUpdateError:
            switch error {
            case .notARegularFile(let name): MetadataIOError.notARegularFile(name)
            case .locked(let name): MetadataIOError.locked(name)
            case .cleanupFailed(let path, _): MetadataIOError.cleanupFailed(path)
            case .swapFailed: CocoaError(.fileWriteUnknown)
            case .swapUncertain: error
            }
        case is UndoError:
            MetadataIOError.verificationFailed("it could not be shown that the mend can be undone")
        case is MP4Error, is MP3Error, is DecodeError:
            CocoaError(.fileReadCorruptFile)
        default:
            // What BookMend's checks of the mended copy throw has no public type.
            String(reflecting: type(of: error)).hasPrefix("BookMend.")
                ? MetadataIOError.verificationFailed("the mended copy was not as it should be") : error
        }
    }

    /// Whether an error says that a file could not be read or written now, and nothing of
    /// the file itself.
    static func isReadFailure(_ error: Error) -> Bool { error is POSIXError || error is CocoaError }
}

extension FileListen {
    /// The listen as it stands for the file once it was mended. Where the damage was
    /// replaced with silence, none is left. No other mend touches the sound, so what was
    /// heard goes on with the file; but only where it was heard of the very file that was mended.
    fileprivate func afterMend(silenced: Bool, _ rewrite: FileRewrite) -> FileListen {
        guard describes(rewrite.before) else { return self }
        var listen = self
        listen.size = rewrite.after.size
        listen.modified = rewrite.after.modified
        if silenced {
            listen.findings.removeAll { $0.fault == .soundDamaged }
            listen.damagedPackets = []
            listen.silenceRefused = nil
        }
        return listen
    }
}

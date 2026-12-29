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
    /// Said by an edit of a file that was mended before.
    public static let mendNotUndoable = "Its details were saved, but it could not be kept as it was before, "
        + "so its earlier mend can no longer be undone."
    /// The same, where it is not known whether it was mended.
    public static let mendMaybeNotUndoable = "Its details were saved, but it could not be kept as it was before. "
        + "If it was mended earlier, that can no longer be undone."
    public static let keepsChanging = "It was changed while it was being mended."
    /// Said when a book's parts are to be put in order.
    public static let partsKeptOutside = "This book is kept where its files are, so its parts are left as they are."
    public static let partsChanged = "The audio files of this book are not the ones the order was chosen for, "
        + "so nothing was changed."
    public static let orderChanged = "The order of this book's parts is not what it was when it was shown, "
        + "so nothing was changed. Ask for it again."
    public static let noTrackOrder = "The track numbers of this book's parts give no order: "
        + "a part has none, or two have the same."
    /// Said of a part, where the marks of its book could not go with the parts.
    public static let marksLeft = "Its length could not be read, so the bookmarks and marks of this book "
        + "were left at the times they had."
}

/// The orders of a book's parts as a person was shown them, by the files' paths: rows are
/// given new ids by a save.
public struct PartsOrderShown: Equatable, Sendable {
    public var byTracks: [String]?
    public var byNames: [String]
    public var namesGoAgainstDiscs: Bool

    public init(byTracks: [String]?, byNames: [String], namesGoAgainstDiscs: Bool) {
        self.byTracks = byTracks
        self.byNames = byNames
        self.namesGoAgainstDiscs = namesGoAgainstDiscs
    }
}

/// How the track and disc numbers in a file's tags are read.
typealias TrackNumberReader = (_ url: URL) -> TrackNumber

/// The numbers in the tags of a book's parts, by the files' rows.
typealias PartNumbers = [Int64: TrackNumber]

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
    /// checked, and its print to be worked out (`fillInContentPrints`). The print it had is
    /// kept among its earlier ones.
    /// `hadChanged`: the file was not the one of its print before the mend either. The print
    /// stays then, so that it is still found to have changed.
    /// `before`: the size and date the file had right before; nil when they are not known.
    mutating func noteChanged(
        _ index: Int, at url: URL, undoFile: String, hadChanged: Bool, before: QuickFileStamp? = nil
    ) {
        let print = rows[index].contentPrint
        var state = AudioMendState(path: url.path, undoFile: undoFile, printBefore: print)
        state.stampBefore = before
        states.append((index, state))
        newRows[index].checked = nil
        if let print, !print.isEmpty, !hadChanged {
            newRows[index].replacePrint(with: "")
            newRows[index].contentPrint = nil
        }
    }
}

/// What undoing one mend came to.
enum MendUndone: Equatable {
    /// The file is as it was before the mend: `now`, or it was already.
    case undone(now: Bool)
    /// The mend cannot be undone, and the file was not touched.
    case left(Reason)

    enum Reason: Equatable {
        /// The file is not as the mend left it.
        case changed
        /// No file is there, and its library can be read.
        case notThere
        /// What would undo it is gone, makes no sense, or does not give the file back.
        case unusable
    }
}

/// Carries an error thrown at a checkpoint past everything that would put files back.
private struct CutShort: Error {
    let error: Error
}

/// A file is no longer the one it was right before its mend.
private struct ChangedMeanwhile: Error {}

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
    /// before BookMend is called the file is compared with the listen once more; one that
    /// changed while its print was worked out is refused.
    ///
    /// A file that is refused is named in the answer with why, and the others go on. An
    /// error ends the call: the files mended before it are put back, nothing is recorded
    /// for undo, and it is thrown. Where one cannot be put back (its drive went away),
    /// it is recorded as mended, so that Undo can put it back later, and
    /// `LibraryError.rollbackIncomplete` names it.
    ///
    /// What is being mended is recorded on the disk before the first file is touched
    /// (`MendIntent`): when the app stops dead, the files already mended are put back
    /// when the library is next opened (`recoverInterruptedMend`).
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
        try mendAudio(fileIds.map { ($0, kinds) }, progress: progress, isCancelled: isCancelled)
    }

    /// The same, where each file is mended in its own ways. A file named twice is mended as it
    /// is named first.
    @discardableResult
    public func mendAudio(
        _ wanted: [(fileId: Int64, kinds: Set<AudioMendKind>)], progress: (Double) -> Void = { _ in },
        isCancelled: () -> Bool = { false }
    ) throws -> MendReport {
        try refuseWhileLayoutChangeIsInterrupted()
        let work = try startWork()
        defer { withExtendedLifetime(work) {} }
        var report = MendReport()
        // The files of each book together, in the order asked for.
        var chosen: [(bookId: Int64, files: [(id: Int64, size: Int64)])] = []
        let token = PendingOperation().token
        var intent = MendIntent(token: token, files: [])
        var places: [Int64: Int] = [:]
        var seen = Set<Int64>()
        // Those no mend touches, wherever their book is said to be kept.
        var outside = Set<Int64>()
        var kinds: [Int64: Set<AudioMendKind>] = [:]
        for (id, wantedKinds) in wanted where seen.insert(id).inserted {
            kinds[id] = wantedKinds
            guard let file = try store.file(id: id), let bookId = file.bookId else { throw LibraryError.fileNotFound(id) }
            let place = places[bookId] ?? chosen.count
            if place == chosen.count {
                places[bookId] = place
                chosen.append((bookId, []))
            }
            let url = store.url(for: file)
            let stamp = QuickFileStamp(of: url)
            chosen[place].files.append((id, stamp?.size ?? 0))
            let path = recordPath(url)
            if isInsideLibrary(path) {
                intent.files.append(
                    .init(path: path, undoFile: Self.mendUndoName(id), size: stamp?.size, modified: stamp?.modified))
            } else {
                outside.insert(id)
            }
        }
        guard !chosen.isEmpty else { return report }
        intent.folders = mendFolders(of: intent.files)
        let total = Double(max(1, chosen.reduce(0) { $0 + $1.files.reduce(0) { $0 + $1.size } }))
        var before = 0.0

        var works: [MendingBook] = []
        do {
            if !intent.files.isEmpty { try writeMendIntent(intent) }
            try reachedInMend(.recorded)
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
                    if outside.contains(file.id) {
                        report.refused.append((file.id, MendReason.keptOutside))
                    } else {
                        try mend(
                            index, of: &works[works.count - 1], kinds: kinds[file.id] ?? [], token: token, report: &report,
                            progress: { progress(min(1, before + $0 * share)) }, isCancelled: isCancelled)
                    }
                    guard !report.stopped else { break books }
                    try reachedInMend(.mended(works.reduce(0) { $0 + $1.states.count }))
                    before += share
                    progress(min(1, before))
                }
            }
        } catch let stop as CutShort {
            throw stop.error
        } catch {
            try takeBack(works, token: token, after: Self.plainMendError(error))
        }

        works.removeAll { $0.states.isEmpty }
        guard !works.isEmpty else {
            removeMendData(token: token)
            return report
        }
        for index in works.indices { settlePartsAfterMend(of: &works[index]) }
        try commitMends(works, token: token)
        nameByNewRows(&report, of: works)
        return report
    }

    /// What undoes the mend of a file is called, in the operation's undo folder.
    private static func mendUndoName(_ id: Int64) -> String { "\(id).bookmend-undo.json" }

    private func reachedInMend(_ stage: MendCheckpoint) throws {
        do { try mendCheckpoint?(stage) } catch { throw CutShort(error: error) }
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
        let undoName = Self.mendUndoName(id)
        let undoFile = undoFolder(token).appendingPathComponent(undoName)

        var wanted = kinds
        var made: (outcome: MendOutcome, rewrite: FileRewrite?)?
        var attempts = 0
        var hadChanged = false
        // The print of the file right before, and the damage that is filled with silence.
        var printBefore: String?, lost: FileFinding?
        var isBegun = false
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
            if !isBegun {
                try noteMendBegun(undoName, token: token)
                isBegun = true
            }
            do {
                let noted = try FileRewrite.noting(url) { () -> MendOutcome? in
                    // The damaged pieces are places in the file listened to, and in no other.
                    if let heard, !heard.listen.describes(fileAt: url) { return nil }
                    let stamp = QuickFileStamp(of: url)
                    if let print = row.contentPrint, !print.isEmpty, let now = try ContentPrint.ofAudio(url) {
                        // One it was before, put back by hand, is no other file.
                        hadChanged = now != print && !row.earlierPrints.contains(now)
                        printBefore = now
                    }
                    // Reading all of its sound takes a while: it may have changed meanwhile.
                    if let stamp, QuickFileStamp(of: url) != stamp { throw ChangedMeanwhile() }
                    return try audioMender(url, only, heard?.result, undoFile)
                }
                made = noted.value.map { ($0, noted.rewrite) }
                lost = heard?.listen.findings.first { $0.fault == .soundDamaged }
            } catch is ChangedMeanwhile {
                report.refused.append((id, MendReason.keepsChanging))
                return
            } catch SafeUpdateError.swapUncertain(let place, let reason) {
                // The mended file is whole, but under another name, and nothing is at its own.
                work.noteChanged(index, at: url, undoFile: undoName, hadChanged: hadChanged)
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
            (id, fault == .soundDamaged ? AudioFaults.plainRefusal(why) : AudioFaults.plainStructureRefusal(why))
        }
        // With no record of how to undo it, nothing was changed.
        guard made.outcome.undo != nil else { return }
        let mended = Set(made.outcome.mended.compactMap { AudioMendKind($0) })
        // Noted before anything else is asked of the file: whatever fails from here on,
        // it is known to be mended.
        work.noteChanged(index, at: url, undoFile: undoName, hadChanged: hadChanged, before: made.rewrite?.before)
        report.mended.append((id, AudioMendKind.allCases.filter(mended.contains)))
        if mended.contains(.length) { work.lengthWasSet = true }
        guard let rewrite = made.rewrite else { throw CocoaError(.fileReadUnknown) }
        // What was filled before is in the file still, if it is the file it was filled in.
        var filled = work.rows[index].filled(in: rewrite.before, print: printBefore)
        if mended.contains(.silence), var lost {
            // Its pieces are places in the file as it was.
            lost.spans = lost.spans?.map { FileSpan(start: $0.start, end: $0.end) }
            filled = FilledDamage(damage: lost)
        }
        try noteMended(
            index, of: &work, silenced: mended.contains(.silence), filled: filled, hadChanged: hadChanged, rewrite: rewrite)
    }

    /// What a mend with silence of one file rests on: the listen that is kept, where it
    /// holds for the file as it is, or one made now where damage was found and it does not.
    private func damage(
        in index: Int, of work: inout MendingBook, progress: (Double) -> Void, isCancelled: () -> Bool
    ) throws -> DamageHeard {
        let row = work.rows[index]
        let url = store.url(for: row)
        guard let kept = row.checked?.listen else { return .refused(MendReason.listenFirst) }
        // Heard as sound, and the same file still.
        guard kept.hasDamage || !kept.describes(fileAt: url) else { return .none }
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
        guard let keptId = try keep(listen, of: row, inBook: work.id) else { return .refused(ListenText.changed) }
        work.rows[index].checked = try store.file(id: keptId)?.checked ?? .keeping(listen, with: row.checked)
        work.newRows[index].checked = work.rows[index].checked
        guard listen.hasDamage else { return .refused(MendReason.soundNow) }
        if let why = listen.silenceRefused { return .refused(why) }
        return .found(listen, result)
    }

    /// Brings a mended file's row up to date: its print, and what is still wrong with it, by
    /// asking the quick check again. `filled`: the damage that is silence in it now. Any mend can give a file another print: that of the
    /// chapters adds their titles as it adds sound.
    private func noteMended(
        _ index: Int, of work: inout MendingBook, silenced: Bool, filled: FilledDamage?, hadChanged: Bool, rewrite: FileRewrite
    ) throws {
        var row = work.rows[index]
        let url = store.url(for: row)
        let known = row.checked
        let old = hadChanged ? "" : row.contentPrint ?? ""
        let print = old.isEmpty && filled == nil ? nil : try ContentPrint.ofAudio(url)
        if !old.isEmpty, let print, print != old { row.replacePrint(with: print) }
        let alone = work.rows.filter { $0.role == .audio }.count == 1
        var checked = FileChecked(
            size: rewrite.after.size, modified: rewrite.after.modified,
            // Its print is of the file as it is, so there is none to compare it with; but for
            // one that had changed before, whose print is still the one it came with.
            findings: try checkAudio(url, alone, hadChanged ? row.contentPrint : nil, metadataIO),
            audioChecks: FileChecked.currentAudioChecks)
        // What comparing the book's files found stays until they are compared again.
        checked.setParts(known?.findings.filter { $0.fault.isFoundAcrossParts } ?? [], key: known?.partsKey)
        checked.listen = known?.listen.map { $0.afterMend(silenced: silenced, rewrite) }
        checked.filled = filled?.adding(print)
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

    /// Records the mends as one operation. Where that fails and a file cannot be put back
    /// either, the record of the mend stays, and it is put back when the library is next opened.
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
        do { try reachedInMend(.committed) } catch let stop as CutShort { throw stop.error }
        removeMendIntent(token: token)
    }

    /// Puts back the files mended before `error` ended the call, the last first, and throws
    /// it. Those that cannot be put back are recorded as the mended files they are.
    private func takeBack(_ works: [MendingBook], token: String, after error: Error) throws -> Never {
        var left: [MendingBook] = []
        var stranded: [String] = []
        for var work in works.reversed() {
            work.states.removeAll { index, state in
                do {
                    switch try undoMend(state, token: token) {
                    case .undone:
                        work.newRows[index] = work.rows[index]
                        return true
                    case .left(.changed):
                        stranded.append("\(state.path) (mended, and changed since, so it was left as it is)")
                    case .left(.notThere):
                        stranded.append("\(state.path) (mended, and not there now: Undo can put it back once it is)")
                    case .left(.unusable):
                        stranded.append("\(state.path) (mended, and what would undo that cannot be used)")
                    }
                } catch {
                    stranded.append("\(state.path) (mended, and Undo can put it back later)")
                }
                return false
            }
            guard !work.states.isEmpty else { continue }
            left.append(work)
        }
        guard !left.isEmpty else {
            removeMendData(token: token)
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

    /// As below, for a mend that Undo is to take back.
    func undoMend(_ state: AudioMendState, token: String) throws -> MendUndone {
        try undoMend(URL(fileURLWithPath: state.path), undoFile: state.undoFile, token: token)
    }

    /// Puts one mended file back as it was, byte for byte, or leaves it exactly as it is.
    /// - Throws: When that failed for a reason that may pass: the file, or what undoes its
    ///   mend, could not be read or written now, or is locked. It can be tried again.
    func undoMend(_ url: URL, undoFile: String, token: String) throws -> MendUndone {
        guard let record = try mendRecord(undoFile, token: token) else { return .left(.unusable) }
        do {
            try Undo.revert(url, with: record)
            return .undone(now: true)
        } catch UndoError.mendNeverFinished {
            // Already as it was: an undo that was cut short, or a mend that was.
            return .undone(now: false)
        } catch UndoError.fileChangedSince, SafeUpdateError.notARegularFile {
            return .left(.changed)
        } catch is UndoError {
            return .left(.unusable)
        } catch let error where error is MP4Error || error is MP3Error || error is DecodeError {
            return .left(.unusable)
        } catch {
            if isTrulyMissing(url) { return .left(.notThere) }
            throw error
        }
    }

    /// What undoes a mend, as BookMend wrote it; nil when it is gone or makes no sense. Only
    /// a file in the operation's own undo folder is read, whatever the snapshot says.
    /// - Throws: When it could not be read now.
    private func mendRecord(_ name: String, token: String) throws -> UndoRecord? {
        guard Self.isUndoFileName(name), !leadsAway(undoFolder(token)) else { return nil }
        let url = undoFolder(token).appendingPathComponent(name)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let code = errno
            if isTrulyMissing(url) { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        // Not one a link leads to.
        guard info.st_mode & S_IFMT == S_IFREG else { return nil }
        let data = try Data(contentsOf: url)
        return try? JSONDecoder().decode(UndoRecord.self, from: data)
    }

    /// Whether a name can be that of a file in an operation's own undo folder, and not lead
    /// out of it.
    static func isUndoFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.utf8.contains(UInt8(ascii: "/")) && !name.utf8.contains(0) && name != "." && name != ".."
    }

    /// Whether nothing is at a path though its place can be read: the library's folder is
    /// there, and no folder on the way is a link, or a drive, that leads nowhere now.
    func isTrulyMissing(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) != 0, errno == ENOENT || errno == ENOTDIR else { return false }
        guard store.booksAreReachable, DriveProbe.shared.answers(url) else { return false }
        var above = url.deletingLastPathComponent()
        while above.pathComponents.count > 1 {
            if lstat(above.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFLNK else { return above.path != "/Volumes" }
                // A link that leads to a folder can be read as well as the folder can.
                guard stat(above.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return false }
                return above.resolvingSymlinksInPath().path != "/Volumes"
            }
            guard errno == ENOENT || errno == ENOTDIR else { return false }
            above = above.deletingLastPathComponent()
        }
        return true
    }

    /// An error of putting a mended file back, as a sentence.
    static func describeMend(_ error: Error) -> String {
        if case SafeUpdateError.swapUncertain(let place, _) = error {
            return "The file that was put back could not be given its name, and is at \(place)"
        }
        return describe(plainMendError(error))
    }

    // MARK: Edits after a mend

    /// The books the journal still holds a mend of, worked out once for each operation
    /// (`token` is its own): what is written into their files must be undone to the last
    /// byte, or the mend cannot be undone after it. A book that a mended one was merged
    /// into has its files, and counts too. Nil when the journal could not be read: any book
    /// may then have one.
    func booksWithMends(for token: String) -> Set<Int64>? {
        if let known = mendedBooks, known.token == token { return known.books }
        mendLookups += 1
        guard let snapshots = try? readMends?() ?? store.snapshotsSinceFirstMend() else {
            mendedBooks = (token, nil)
            return nil
        }
        var books = Set<Int64>()
        for data in snapshots {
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

    // MARK: Putting parts in order

    static let trackNumberWithBookMend: TrackNumberReader = { TrackNumbers.read($0) }

    /// The two orders a book's audio files can be put in as its parts, each as the ids of
    /// their rows as they are now: a save gives a book's files new ones.
    ///
    /// By track number the disc comes first: the one in the tags, or else the one the name of
    /// the file's folder gives ("CD 2"). It is nil when a part has no track number, or two have
    /// the same place, as the order would be a guess then. By name, numbers count as numbers.
    ///
    /// `namesGoAgainstDiscs`: the order by name puts a part of a later disc before one of an
    /// earlier disc, by the tags alone, in which the discs stay (`putPartsInOrder`).
    ///
    /// Each file's tags are read once, and no other book's.
    /// - Throws: When a file could not be read now.
    public func partsOrder(
        ofBook bookId: Int64
    ) throws -> (byTracks: [Int64]?, byNames: [Int64], namesGoAgainstDiscs: Bool) {
        guard try store.book(id: bookId) != nil else { throw LibraryError.bookNotFound(bookId) }
        guard let layout = partsLayout(of: try store.files(bookId: bookId)) else { return (nil, [], false) }
        let numbers = try partNumbers(of: layout)
        return (
            Self.trackOrder(of: layout, numbers), layout.files.compactMap(\.id), Self.namesGoAgainstDiscs(layout, numbers))
    }

    private static func namesGoAgainstDiscs(_ layout: PartsLayout, _ numbers: PartNumbers) -> Bool {
        let discs = layout.files.compactMap(\.id).map { numbers[$0]?.disc ?? 0 }
        return zip(discs, discs.dropFirst()).contains { $0 > $1 }
    }

    /// Puts a book's audio files in order as its parts, by the order the person chose
    /// (`partsOrder`): a save with `BookEdit.audioOrder`, so the files are named and numbered
    /// in it as one operation, which Undo takes back. What was found of the order is dropped,
    /// and the next Check Files compares the files again.
    ///
    /// The disc numbers in the tags stay as they are. So where the order by name puts a part of a
    /// later disc before one of an earlier disc (one with no disc number counts as before the
    /// first: `namesGoAgainstDiscs`), the next Check Files finds `partsOrder` again. That is
    /// true: a player that sorts by disc plays the book in another order.
    ///
    /// Nothing is renamed or written where the names and the numbers are in that order already.
    /// A part that is missing or there twice is left as it is.
    ///
    /// - Parameter shown: The orders the person was shown. Where the files give others now,
    ///   nothing is changed, and the outcome says so. Nil when none were shown.
    /// - Returns: The outcome for the book, as `save` gives it.
    /// - Throws: As `save`, and when a file could not be read now. Nothing is changed then.
    @discardableResult
    public func putPartsInOrder(bookId: Int64, order: PartOrder, shown: PartsOrderShown? = nil) throws -> [SaveOutcome] {
        guard store.booksAreReachable else { throw LibraryError.booksNotReachable }
        try refuseWhileLayoutChangeIsInterrupted()
        let work = try startWork()
        defer { withExtendedLifetime(work) {} }
        guard let book = try store.book(id: bookId) else { throw LibraryError.bookNotFound(bookId) }
        guard !book.keptOutside else { return [.failed(bookId: bookId, reason: MendReason.partsKeptOutside)] }
        var rows = try store.files(bookId: bookId)
        let unchanged = SaveOutcome.saved(
            bookId: bookId, refiled: false, appOnlyFields: Set(book.appOnlyFields), fileProblems: [])
        guard let layout = partsLayout(of: rows) else { return [unchanged] }
        let numbers = try partNumbers(of: layout)
        let wanted: [Int64]
        switch order {
        case .names:
            wanted = layout.files.compactMap(\.id)
        case .tracks:
            guard let byTracks = Self.trackOrder(of: layout, numbers) else {
                return [.failed(bookId: bookId, reason: MendReason.noTrackOrder)]
            }
            wanted = byTracks
        }
        if let shown {
            let paths = Dictionary(layout.files.map { ($0.id, $0.path) }, uniquingKeysWith: { first, _ in first })
            let now = PartsOrderShown(
                byTracks: Self.trackOrder(of: layout, numbers)?.compactMap { paths[$0] }, byNames: layout.files.map(\.path),
                namesGoAgainstDiscs: Self.namesGoAgainstDiscs(layout, numbers))
            guard now == shown else { return [.failed(bookId: bookId, reason: MendReason.orderChanged)] }
        }

        if rows.filter({ $0.role == .audio }).compactMap(\.id) == wanted, Self.isInOrder(wanted, layout, numbers) {
            let known = rows
            Self.forgetComparison(of: &rows, dropping: .partsOrder)
            let changed = zip(known, rows).filter { $0.checked != $1.checked }.compactMap(\.1.id)
            try store.changeChecked(ofFiles: changed) { _, checked in checked?.forgetParts(dropping: .partsOrder) }
            return [unchanged]
        }
        var edit = BookEdit(book: book)
        edit.audioOrder = wanted
        partNumbersRead = numbers
        defer { partNumbersRead = [:] }
        // The book's own: the save can write other editions of it too.
        let name = book.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return try save([edit], named: "Put the parts of \(name.isEmpty ? "a book" : name) in order")
    }

    /// A book's rows with its audio files in this order, and its others where they were. Nil
    /// when the order does not name each of its audio files exactly once.
    static func rows(_ rows: [BookFile], audioOrder: [Int64]) -> [BookFile]? {
        var audio: [Int64: BookFile] = [:]
        for row in rows where row.role == .audio { if let id = row.id { audio[id] = row } }
        guard audioOrder.count == audio.count, Set(audioOrder) == Set(audio.keys) else { return nil }
        var parts = audioOrder.compactMap { audio[$0] }.makeIterator()
        return rows.map { $0.role == .audio ? parts.next() ?? $0 : $0 }
    }

    /// Which of a book's files, as they are to be, need their part number written: none where
    /// the names and the numbers are in this order already, and otherwise those that do not
    /// have the number of their place.
    /// - Throws: When a file could not be read now.
    func partsToNumber(in rows: [BookFile]) throws -> Set<Int> {
        guard let layout = partsLayout(of: rows) else { return [] }
        let order = rows.filter { $0.role == .audio }.compactMap(\.id)
        let numbers = Set(partNumbersRead.keys) == Set(order) ? partNumbersRead : try partNumbers(of: layout)
        guard !Self.isInOrder(order, layout, numbers) else { return [] }
        let parts = Self.partPositions(for: rows.map(\.role))
        return Set(rows.indices.filter { index in
            guard let part = parts[index], let number = rows[index].id.flatMap({ numbers[$0] }) else { return false }
            return number.track != part.index || number.total != part.count
        })
    }

    /// What an order of a book's parts means for its marks.
    struct MarksOfOrder {
        /// How their times change.
        var move: PartsMove?
        /// The order alone, of a book that has no bookmark or mark by time: no file is read then.
        var unmarked: PartsOrdered?
        /// Which of the files has no length to go by. Nothing is moved then: with a guess the
        /// marks would be at other sound, and nothing would show it.
        var withoutLength: Int?
    }

    /// For parts that go from the order of `rows` to that of `files`, which are the same ones
    /// where they are now. Empty where they stay in order.
    ///
    /// - Parameter written: Which of `files` are to have their tags written.
    func marksOfOrder(
        of bookId: Int64, from rows: [BookFile], to files: [WorkingFile], written: Set<Int>
    ) throws -> MarksOfOrder {
        let before = rows.filter { $0.role == .audio }.compactMap(\.id)
        let parts = files.indices.filter { files[$0].role == .audio }
        let order = parts.compactMap { files[$0].existing?.id }.compactMap(before.firstIndex(of:))
        guard order.count == before.count, order != Array(before.indices) else { return MarksOfOrder() }
        guard try store.hasMarksByTime(bookId: bookId) else {
            return MarksOfOrder(unmarked: PartsOrdered(bookId: bookId, order: order))
        }
        var seconds = [Double](repeating: 0, count: before.count)
        for (part, index) in zip(order, parts) {
            let file = files[index]
            // Read by this save already, where its tags are to be written.
            let length = written.contains(index)
                ? Self.usableLength(file.before?.metadata.durationSeconds) : partLength(file.existing, at: file.url)
            guard let length else { return MarksOfOrder(withoutLength: index) }
            seconds[part] = length
        }
        return MarksOfOrder(move: PartsMove(bookId: bookId, seconds: seconds, order: order))
    }

    /// The move an order was whose lengths were not read when it was made, once every part is
    /// back where `rows`, those from before it, have it.
    /// - Returns: No move where a part has no length to go by, and then the name of that part.
    /// - Throws: `LibraryError.undoCutShort` where a part cannot be opened now, which is not
    ///   the same as having no length: once this Undo is committed the marks cannot be moved.
    func partsMove(_ ordered: PartsOrdered, rows: [BookFile]) throws -> (move: PartsMove?, withoutLength: String?) {
        var seconds: [Double] = []
        for row in rows where row.role == .audio {
            let url = store.url(for: row)
            var length = partLength(row, at: url)
            if length == nil {
                do {
                    guard try isThereToRead(url) else { return (nil, url.lastPathComponent) }
                } catch {
                    throw LibraryError.undoCutShort(
                        "\"\(url.lastPathComponent)\" could not be opened to see how long it is, and the book's bookmarks and marks "
                            + "go by that: \(Self.describe(error))", canTryAgain: true)
                }
                // It opens now, so what kept it from being read may have passed.
                length = partLength(row, at: url)
            }
            guard let length else { return (nil, url.lastPathComponent) }
            seconds.append(length)
        }
        return (PartsMove(bookId: ordered.bookId, seconds: seconds, order: ordered.order), nil)
    }

    /// Whether a file of the library is there and can be read. False only for one that was
    /// taken away: where the library's folder is gone too, its drive is away.
    /// - Throws: When the file cannot be read now.
    private func isThereToRead(_ url: URL) throws -> Bool {
        if try Self.stampNow(url) == nil, try Self.stampNow(layout.root) != nil { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        _ = try handle.read(upToCount: 1)
        return true
    }

    /// The length a player is told a part has (`FileMetadataIO.read`), from what is known of the
    /// file where that will do. Nil when there is none to go by.
    private func partLength(_ row: BookFile?, at url: URL) -> Double? {
        if let problem = row?.lengthProblem { return Self.usableLength(problem.trueSeconds) }
        if let unmeasured = row?.lengthUnmeasured, unmeasured.describes(fileAt: url) {
            return Self.usableLength(unmeasured.statedSeconds)
        }
        if let measured = row?.lengthMeasured, measured.describes(fileAt: url) { return Self.usableLength(measured.seconds) }
        if let readPartLength { return Self.usableLength(try? readPartLength(url)) }
        return Self.usableLength(try? metadataIO.read(url).metadata.durationSeconds)
    }

    private static func usableLength(_ seconds: Double?) -> Double? {
        seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    /// The numbers in the tags of a book's parts.
    /// - Throws: When a file could not be read now, which is not the same as having none.
    private func partNumbers(of layout: PartsLayout) throws -> PartNumbers {
        var numbers: PartNumbers = [:]
        for (file, url) in zip(layout.files, layout.urls) {
            guard let id = file.id else { continue }
            numbers[id] = try AudioFaults.trackNumber(of: url, readTrackNumber)
        }
        return numbers
    }

    /// The disc and the track of each part that has a track number, by its row.
    private static func partPlaces(in layout: PartsLayout, _ numbers: PartNumbers) -> [Int64: [Int]] {
        var places: [Int64: [Int]] = [:]
        for (file, path) in zip(layout.files, layout.paths) {
            guard let id = file.id, let number = numbers[id], let track = number.track else { continue }
            let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            places[id] = [number.disc ?? discNumber(ofFolder: folder) ?? 0, track]
        }
        return places
    }

    /// The disc a folder's name gives ("CD1", "Disc 2"), read as the check of the parts reads it.
    private static func discNumber(ofFolder name: String) -> Int? {
        name.range(of: #"^(cd|disc|disk|part)[ _-]*\d+\b"#, options: [.regularExpression, .caseInsensitive])
            .flatMap { Int(name[$0].drop { !$0.isNumber }.prefix(9)) }
    }

    private static func trackOrder(of layout: PartsLayout, _ numbers: PartNumbers) -> [Int64]? {
        let places = partPlaces(in: layout, numbers)
        guard places.count == layout.files.count, Set(places.values).count == places.count else { return nil }
        return places.sorted { $0.value.lexicographicallyPrecedes($1.value) }.map(\.key)
    }

    /// Whether a book's parts are in this order by everything a player goes by: their names,
    /// sorted with numbers as numbers and plainly, and the track numbers there are.
    private static func isInOrder(_ order: [Int64], _ layout: PartsLayout, _ numbers: PartNumbers) -> Bool {
        guard layout.files.compactMap(\.id) == order else { return false }
        let names = layout.paths.map { $0 as NSString }
        for (a, b) in zip(names, names.dropFirst()) where a.deletingLastPathComponent == b.deletingLastPathComponent {
            let plain = a.lastPathComponent.compare(
                b.lastPathComponent, options: [.caseInsensitive, .widthInsensitive, .forcedOrdering], locale: .current)
            if plain == .orderedDescending { return false }
        }
        let places = partPlaces(in: layout, numbers)
        let known = order.compactMap { places[$0] }
        return zip(known, known.dropFirst()).allSatisfy { $0.lexicographicallyPrecedes($1) }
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
        case PartsError.unreadable(let path, _):
            CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: path])
        case let error as POSIXError:
            plainReadError(error)
        default:
            // What BookMend's checks of the mended copy throw has no public type.
            String(reflecting: type(of: error)).hasPrefix("BookMend.")
                ? MetadataIOError.verificationFailed("the mended copy was not as it should be") : error
        }
    }

    /// An error of BookMend's reading of a file, which names the file, as the one the system's
    /// own reading gives: that one is said in words, with the file's name. Any other is left
    /// as it is.
    private static func plainReadError(_ error: POSIXError) -> Error {
        guard let path = error.userInfo[NSFilePathErrorKey] as? String else { return error }
        let code: CocoaError.Code
        switch error.code {
        case .ENOENT, .ENOTDIR: code = .fileReadNoSuchFile
        case .EACCES, .EPERM: code = .fileReadNoPermission
        case .EIO, .ENXIO, .ENODEV, .ESTALE, .ETIMEDOUT, .ENOTCONN, .EBADF, .EHOSTDOWN, .EHOSTUNREACH, .ENETDOWN,
             .ENETUNREACH, .ECONNRESET: code = .fileReadUnknown
        default: return error
        }
        // The name of a working copy says nothing to anyone.
        let isCopy = isBookMendCopy((path as NSString).lastPathComponent)
        return CocoaError(code, userInfo: isCopy ? [:] : [NSFilePathErrorKey: path])
    }

    /// Whether an error says that a file could not be read or written now, and nothing of
    /// the file itself.
    static func isReadFailure(_ error: Error) -> Bool { error is POSIXError || error is CocoaError }
}

extension FileListen {
    /// The listen as it stands for the file once it was mended. Where the damage was
    /// replaced with silence, none is left; `FileChecked.filled` says what there was. No other mend touches the sound, so what was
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

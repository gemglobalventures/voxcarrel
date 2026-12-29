import BookMend
import Foundation

/// What re-encoding the files of a book that differ in format came to. Each file is named
/// by its row as it is afterwards.
public struct ReencodeReport: Sendable {
    /// The files that were re-encoded, and recorded as such.
    public var reencoded: [Int64] = []
    /// The files that differ and were not, each with why. One that is the book's no longer is
    /// named by the row it had. A file that was re-encoded and differs still is here too.
    public var refused: [(Int64, String)] = []
    /// The files as they were before that are still in the library folder: the Trash would
    /// not take one, or what is at its name now is not the file the re-encode made.
    public var keptAt: [URL] = []
    /// How many of the files as they were before are in the Trash.
    public var trashed = 0

    public init() {}
}

/// A file BookMend has just put a re-encoded one in place of.
private struct ReencodedFile {
    /// Its row as it was when the re-encode began.
    let row: BookFile
    let url: URL
    /// The file as it was before. It can be given another name (`setAside`).
    var kept: URL
    /// The size and date it had as the encode began; nil when they are not known.
    var keptStamp: QuickFileStamp?
    /// Whether it was changed while it was encoded: the new file was made from what it held then.
    var wasChanged = false
    /// The size and date of the new file as it took its name, and its print; nil when they could
    /// not be read. They tell it from any file that is put there later.
    let stamp: QuickFileStamp?
    let print: String?
    /// The print of the file as it was.
    let printBefore: String?

    /// Reads the sound of the new file.
    /// - Parameter stamp: That of the new file, as it was swapped in.
    init(row: BookFile, url: URL, kept: URL, stamp: QuickFileStamp?, printBefore: String?) {
        self.row = row
        self.url = url
        self.kept = kept
        self.stamp = stamp
        self.printBefore = printBefore
        let read = (try? ContentPrint.ofAudio(url)) ?? nil
        // Of another file, where that took its place while it was read.
        print = Self.isAt(url, stamp) ? read : nil
    }

    private init(row: BookFile, url: URL, kept: URL, stamp: QuickFileStamp, print: String, printBefore: String?) {
        self.row = row
        self.url = url
        self.kept = kept
        self.stamp = stamp
        self.print = print
        self.printBefore = printBefore
    }

    /// Whether the new file is at its name, as it was made.
    var isInPlace: Bool { Self.isAt(url, stamp) }

    static func isAt(_ url: URL, _ stamp: QuickFileStamp?) -> Bool {
        guard let stamp, LibraryService.isFile(at: url) else { return false }
        return QuickFileStamp(of: url)?.isSame(size: stamp.size, modified: stamp.modified) ?? false
    }

    /// The new file as it is now at `url`, where it may have been moved or tagged since. Nil
    /// when the file there has not its sound.
    func found(at url: URL) -> ReencodedFile? {
        if url == self.url, isInPlace { return self }
        guard let print, LibraryService.isFile(at: url), let now = QuickFileStamp(of: url),
              ((try? ContentPrint.ofAudio(url)) ?? nil) == print
        else { return nil }
        var file = ReencodedFile(row: row, url: url, kept: kept, stamp: now, print: print, printBefore: printBefore)
        file.keptStamp = keptStamp
        return file
    }
}

extension LibraryService {
    /// Re-encodes the audio of a book that is not all of one format: in a book in parts,
    /// each part that differs from most of it, as `Mender.reencodeParts` finds them, and the
    /// book's own files only; a single file that holds more than one format, whole. A little quality
    /// is lost. Part of the work can be done and the rest refused: every file that was
    /// re-encoded is recorded.
    ///
    /// Nothing is replaced before its new file is complete and checked. BookMend leaves each
    /// file as it was beside the new one, as `<name>.before-bookmend.<ext>`. It goes to the
    /// Trash once the catalogue is written, and only if the new file is at its name then.
    /// Where the catalogue cannot be written the files are put back as they were. When the
    /// app stops dead in between, both files are there: the next launch check records the new
    /// one (`recordInterruptedReencodes`) and tells of the other.
    ///
    /// An encode takes minutes, and another program, or another copy of VoxCarrel, can change
    /// the book meanwhile. So the files are done one at a time, each looked at right before and
    /// right after. A file that was changed while it was encoded is put back and refused. One
    /// that was moved or tagged after its swap is recorded as it is now. Where another file has
    /// taken its name since, nothing is recorded or put back: both that one and the original
    /// stay, and it is refused. That original gets another name (`setAside`), or the next
    /// launch check would take the file beside it for the re-encoded one.
    ///
    /// Not undoable through VoxCarrel. If the journal holds an operation that involved this
    /// book, that one and those before it can no longer be undone and are forgotten. The way
    /// back is by hand: the file from the Trash is put in the new one's place, and Check Files
    /// knows it again by its print.
    ///
    /// Blocks for the whole encode, and cannot be stopped. Two rules hold for the caller. It
    /// must never run on a thread of Swift's concurrency pool, as the encode waits there for
    /// work that needs one: enough of them at once would wait for each other for ever. And
    /// nothing else may use this service meanwhile, as at any other time. `LibraryWorker`
    /// keeps both: it runs on a queue of its own, and does one thing at a time.
    public func reencodeMixed(bookId: Int64) throws -> ReencodeReport {
        try refuseWhileLayoutChangeIsInterrupted()
        let work = try startWork()
        defer { withExtendedLifetime(work) {} }
        var report = ReencodeReport()
        let (layout, refused) = try filesToReencode(bookId)
        guard let layout else {
            report.refused = refused
            return report
        }
        var (made, left, refusals) = try reencode(layout)
        try afterReencode?()

        let recorded: [ReencodedFile], unknown: [ReencodedFile]
        do {
            (recorded, unknown) = try record(made, ofBook: bookId)
        } catch {
            try putBack(made, left: left, after: error)
        }

        // The new files are the book's now, and nothing from here on fails the call.
        for file in recorded {
            // An original that was written to since is no longer what the new file was made of.
            guard file.print != nil, file.isInPlace, ReencodedFile.isAt(file.kept, file.keptStamp) else {
                left.append(file)
                continue
            }
            do {
                try trashItem(file.kept)
                report.trashed += 1
                // A book that was moved meanwhile left its folder for this file's sake.
                if !layout.urls.contains(file.url) {
                    removeEmptyFolders(from: file.kept.deletingLastPathComponent())
                }
            } catch { left.append(file) }
        }
        left += unknown
        report.keptAt = left.map { setAside($0).kept }.filter { Self.isFile(at: $0) }
        // The commit wrote the book's rows afresh, under new ids.
        let now = (try? store.files(bookId: bookId)) ?? []
        report.reencoded = recorded.compactMap { file in now.first { store.url(for: $0) == file.url }?.id }
        refusals += unknown.map { ($0.row, MendReason.keepsChanging) }
        report.refused = refusals.compactMap { row, why in
            let index = Self.place(of: row, in: now) ?? now.firstIndex { $0.path == row.path }
            return (index.flatMap { now[$0].id } ?? row.id).map { ($0, why) }
        }
        return report
    }

    /// Where a file of a book is among its rows as they are now: at its path, or, when the
    /// book was moved, where its sound is. Nil when it is not the book's any longer.
    private static func place(of row: BookFile, in rows: [BookFile]) -> Int? {
        let print = row.contentPrint ?? ""
        func isSame(_ other: BookFile) -> Bool { other.allPrints.contains(print) }
        if let index = rows.firstIndex(where: { $0.path == row.path }), print.isEmpty || isSame(rows[index]) { return index }
        guard !print.isEmpty else { return nil }
        // Two parts can hold the same sound.
        let found = rows.indices.filter { rows[$0].role == .audio && isSame(rows[$0]) }
        return found.first { rows[$0].position == row.position } ?? (found.count == 1 ? found[0] : nil)
    }

    /// What `reencodeMixed` would do, with nothing changed: the files it would re-encode, and
    /// those that differ and would be refused, each with why.
    public func reencodePlan(bookId: Int64) throws -> (files: [Int64], refused: [(Int64, String)]) {
        let (layout, refused) = try filesToReencode(bookId)
        guard let layout else { return ([], refused) }
        let plan = try plan(layout)
        return (
            plan.odd.compactMap { layout.files[$0].id },
            plan.refused.compactMap { index, why in layout.files[index].id.map { ($0, why) } })
    }

    /// The audio files of a book as its parts; nil when there are none, or when no file of
    /// the book is VoxCarrel's to change, with why.
    private func filesToReencode(_ bookId: Int64) throws -> (layout: PartsLayout?, refused: [(Int64, String)]) {
        guard let book = try store.book(id: bookId) else { throw LibraryError.bookNotFound(bookId) }
        guard let layout = partsLayout(of: try store.files(bookId: bookId)) else { return (nil, []) }
        // The parts are judged together, so one that lies outside keeps them all from it.
        guard !book.keptOutside, layout.urls.allSatisfy({ isInsideLibrary(recordPath($0)) }) else {
            return (nil, layout.files.compactMap { file in file.id.map { ($0, MendReason.keptOutside) } })
        }
        return (layout, [])
    }

    /// What a re-encode of the files of a book would do; each is named by its place in `layout`.
    private struct Plan {
        /// The files to re-encode, and what to. No target where there is none to.
        var odd: [Int] = []
        var target: AudioTarget?
        /// The files that differ and are not to be, each with why.
        var refused: [(index: Int, reason: String)] = []
    }

    /// Asks BookMend which files differ, and what they are to be made like. Changes nothing.
    private func plan(_ layout: PartsLayout) throws -> Plan {
        var plan = Plan()
        do {
            if layout.files.count == 1 {
                // A name that is not there: without one BookMend looks for an undo file beside the book.
                let noUndoFile = FileManager.default.temporaryDirectory
                    .appendingPathComponent("voxcarrel-\(UUID().uuidString).bookmend-undo.json")
                let outcome = try Mender.mend(layout.urls[0], only: [.reencode], dryRun: true, undoFile: noUndoFile)
                plan.refused = outcome.refused.map { (0, whyNotReencoded($0.1, layout.urls[0])) }
                if outcome.mended.contains(.mixedFormats) {
                    plan.target = try Reencode.target(matching: layout.urls[0])
                    plan.odd = [0]
                }
                return plan
            }
            let outcome = try Mender.reencodeParts(of: BookMend.Book(root: layout.root, files: layout.urls), dryRun: true)
            let places = Dictionary(layout.paths.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            plan.refused = outcome.refused.compactMap { part in
                places[part.name].map { ($0, whyNotReencoded(part.reason, layout.urls[$0])) }
            }
            let odd = outcome.reencoded.compactMap { places[$0.name] }
            guard !odd.isEmpty else { return plan }
            plan.target = try target(of: layout, besides: Set(odd + plan.refused.map(\.index)))
            plan.odd = odd
            return plan
        } catch let refused as Reencode.Refused {
            // Said of the part the others were to be made like.
            let why = AudioFaults.plainReencodeRefusal(refused.reason)
            return Plan(refused: layout.files.indices.map { ($0, why) })
        } catch PartsError.failed {
            // A link or a hidden file is among them.
            return Plan(refused: layout.files.indices.map { ($0, MendReason.notHandled) })
        } catch {
            throw Self.plainMendError(error)
        }
    }

    /// What the files that differ are made like: the first of the others. BookMend leaves out
    /// a part it cannot read as sound without a word, and so it is passed over here.
    private func target(of layout: PartsLayout, besides odd: Set<Int>) throws -> AudioTarget {
        var failure: Error?
        for index in layout.urls.indices where !odd.contains(index) {
            do { return try Reencode.target(matching: layout.urls[index]) } catch { failure = failure ?? error }
        }
        throw failure ?? Reencode.Refused(AudioFaults.notReencoded)
    }

    /// Re-encodes the files of a book that differ, one after the other: what
    /// `Mender.reencodeParts` does, with a look at each file right before and right after. One
    /// that was changed while it was encoded is put back at once.
    ///
    /// - Returns: The files re-encoded; those that should have been put back and could not be;
    ///   and each file that differs and is not re-encoded, or differs still, with why.
    /// - Throws: Only when no file was changed.
    private func reencode(
        _ layout: PartsLayout
    ) throws -> (made: [ReencodedFile], left: [ReencodedFile], refused: [(row: BookFile, reason: String)]) {
        let plan = try plan(layout)
        var refused = plan.refused.map { (row: layout.files[$0.index], reason: $0.reason) }
        var made: [ReencodedFile] = [], left: [ReencodedFile] = []
        guard let target = plan.target else { return ([], [], refused) }
        for index in plan.odd {
            let row = layout.files[index], url = layout.urls[index]
            let before = QuickFileStamp(of: url)
            let kept: URL
            do {
                kept = try Reencode.reencode(url, to: target)
            } catch {
                let reason = (error as? Reencode.Refused)?.reason
                // The only file of a book: nothing was done, and what is wrong is the book's.
                if reason == nil, layout.files.count == 1 { throw Self.plainMendError(error) }
                refused.append((row, whyNotReencoded(reason ?? "", url)))
                continue
            }
            // At once: from here on another file at this name is told from the new one.
            let stamp = QuickFileStamp(of: url)
            // The original's second name kept its size and date. One that is gone can be
            // neither judged nor put back.
            let wasChanged = LibraryService.isFile(at: kept) && !(before.map { ReencodedFile.isAt(kept, $0) } ?? false)
            if wasChanged, (try? putBack(row, at: url, stamp: stamp)) != nil {
                refused.append((row, MendReason.keepsChanging))
                continue
            }
            var file = ReencodedFile(
                row: row, url: url, kept: kept, stamp: stamp, printBefore: (try? ContentPrint.ofAudio(kept)) ?? nil)
            file.keptStamp = before
            file.wasChanged = wasChanged
            if wasChanged {
                refused.append((row, MendReason.keepsChanging))
                left.append(setAside(file))
            } else {
                made.append(file)
            }
        }
        refused += stillDiffering(made, in: layout).map { ($0.row, AudioFaults.stillDiffers) }
        return (made, left, refused)
    }

    /// The re-encoded parts that are not like most of the book all the same. A comparison that
    /// cannot be made is left to the next Check Files, and so is a book of one file.
    private func stillDiffering(_ made: [ReencodedFile], in layout: PartsLayout) -> [ReencodedFile] {
        guard layout.files.count > 1, !made.isEmpty else { return [] }
        let there = zip(layout.urls, layout.paths).filter { Self.isFile(at: $0.0) }
        guard let again = try? Mender.reencodeParts(
            of: BookMend.Book(root: layout.root, files: there.map(\.0)), dryRun: true) else { return [] }
        let odd = Set(again.reencoded.map(\.name) + again.refused.map(\.name))
        let urls = Set(there.filter { odd.contains($0.1) }.map(\.0))
        return made.filter { urls.contains($0.url) && $0.isInPlace }
    }

    /// Why a file was not re-encoded, in plain words. BookMend's own for a locked file are none.
    private func whyNotReencoded(_ reason: String, _ url: URL) -> String {
        let plain = AudioFaults.plainReencodeRefusal(reason)
        guard plain == AudioFaults.notReencoded, Self.isFile(at: url) else { return plain }
        let fm = FileManager.default
        let canBeReplaced = fm.isWritableFile(atPath: url.path) && fm.isWritableFile(atPath: url.deletingLastPathComponent().path)
        return canBeReplaced ? plain : Self.describe(MetadataIOError.locked(url.lastPathComponent))
    }

    /// Writes re-encoded files of one book into the catalogue, in one step: the print of each
    /// is another, and what was known of its sound is of the file it was. The book is read
    /// afresh, as an encode takes minutes.
    ///
    /// - Returns: Those recorded, each where and as it is now, and those that were not found
    ///   among the files of the book, or another file in their place.
    private func record(
        _ made: [ReencodedFile], ofBook bookId: Int64
    ) throws -> (recorded: [ReencodedFile], unknown: [ReencodedFile]) {
        guard let book = try store.book(id: bookId) else { throw LibraryError.bookNotFound(bookId) }
        var rows = try store.files(bookId: bookId)
        var recorded: [ReencodedFile] = [], unknown: [ReencodedFile] = []
        for file in made {
            let index = Self.place(of: file.row, in: rows)
            // One that is not there may be on its way elsewhere, and another may have its name.
            let found = index.flatMap { index in
                file.found(at: rows[index].path == file.row.path ? file.url : store.url(for: rows[index]))
            }
            guard let index, let found else {
                unknown.append(file)
                continue
            }
            rows[index].noteReencoded(from: found.printBefore, to: found.print, stamp: found.stamp)
            recorded.append(found)
        }
        guard !recorded.isEmpty else { return ([], unknown) }
        // The formats are not what they were when the files were compared: nothing is said
        // of them until the next Check Files compares them again.
        Self.forgetComparison(of: &rows, dropping: .mixedFormats)
        var change = LibraryChange()
        change.writes = [.init(book: book, files: rows)]
        change.cutsJournalThrough = try newestBatchInvolving(bookId: bookId, files: rows.map { store.url(for: $0) })
        try beforeCommit?()
        try store.apply(change)
        if change.cutsJournalThrough != nil { forgetUndoData() }
        return (recorded, unknown)
    }

    /// Puts the file that was re-encoded at `url` back as it was. `stamp` is the new file's.
    /// - Throws: When it was moved meanwhile, or something other than its new file is at its
    ///   name. Nothing is changed then.
    private func putBack(_ row: BookFile, at url: URL, stamp: QuickFileStamp?) throws {
        var info = stat()
        let isFree = lstat(url.path, &info) != 0 && errno == ENOENT
        let rows = row.bookId.flatMap { try? store.files(bookId: $0) } ?? []
        let hasMoved = Self.place(of: row, in: rows).map { rows[$0].path != row.path } ?? false
        guard !hasMoved, isFree || ReencodedFile.isAt(url, stamp) else { throw CocoaError(.fileWriteFileExists) }
        try Reencode.revert(url)
    }

    /// Gives an original another name, `<name>.changed.before-bookmend.<ext>`, where what is beside
    /// it is not the file the re-encode made of it. Under its first name the next launch check
    /// would take that for the re-encoded file, and it would never be found to have changed.
    /// Where nothing is beside it the new file may come back, and where the other name is taken
    /// or the move fails it stays as it is.
    ///
    /// - Returns: The same, with the original where it is now.
    private func setAside(_ file: ReencodedFile) -> ReencodedFile {
        var info = stat()
        guard file.kept == Reencode.keptURL(for: file.url), Self.isFile(at: file.kept), lstat(file.url.path, &info) == 0,
              file.wasChanged || file.found(at: file.url) == nil
        else { return file }
        let name = file.url.deletingPathExtension().lastPathComponent + ".changed" + BookScanner.originalMark + file.url.pathExtension
        let other = file.kept.deletingLastPathComponent().appendingPathComponent(name)
        guard (try? FolderMover.renameWithoutReplacing(file.kept, other)) != nil else { return file }
        var moved = file
        moved.kept = other
        return moved
    }

    /// Puts each file back as it was, as the catalogue could not be written, and throws
    /// `error`. One that cannot be is left, as are those of `left`, and named with where the
    /// file as it was is.
    private func putBack(
        _ made: [ReencodedFile], left: [ReencodedFile], after error: Error
    ) throws -> Never {
        var stranded = left
        for file in made.reversed() {
            do { try putBack(file.row, at: file.url, stamp: file.stamp) } catch { stranded.append(file) }
        }
        guard !stranded.isEmpty else { throw error }
        stranded = stranded.map(setAside)
        throw LibraryError.rollbackIncomplete(
            cause: Self.describe(error),
            stranded: stranded.map {
                "\($0.url.path) (\($0.isInPlace ? "re-encoded" : "changed since it was re-encoded"); the file as it was is in the same folder, as \"\($0.kept.lastPathComponent)\")"
            })
    }

    /// Records the files whose re-encode was cut short once the new file was in place and
    /// before the catalogue was written: the new file would otherwise be found to have changed
    /// for good. Only a file is taken for one whose print the catalogue has in the original
    /// left beside it, and not in the file at its name. No file is changed.
    ///
    /// An original can stay for good, where there is no Trash. Its length tells it from the
    /// file the catalogue knows, and the sound of neither is read then.
    ///
    /// - Parameters:
    ///   - originals: The originals found in the library.
    ///   - files: The rows of every book.
    ///   - comparable: A path as one string, however it is spelt.
    /// - Returns: How many were recorded.
    func recordInterruptedReencodes(
        _ originals: [URL], files: [Int64?: [BookFile]], comparable: (URL) -> String
    ) throws -> Int {
        guard !originals.isEmpty else { return 0 }
        var recorded = 0
        var beside: [String: URL] = [:]
        for kept in originals {
            guard let name = Self.nameBeforeKeeping(kept.lastPathComponent) else { continue }
            beside[comparable(kept.deletingLastPathComponent().appendingPathComponent(name))] = kept
        }
        for (bookId, rows) in files {
            guard let bookId else { continue }
            let made = rows.compactMap { row -> ReencodedFile? in
                let url = store.url(for: row)
                guard row.role == .audio, let print = row.contentPrint, !print.isEmpty, let kept = beside[comparable(url)],
                      // Reading one that is not on this Mac would fetch it.
                      !isKeptElsewhere(url), !isKeptElsewhere(kept)
                else { return nil }
                guard let key = ContentPrint.key(of: kept), key.prefix == ContentPrint.prefix(of: print), key.full() == print
                else { return nil }
                let file = ReencodedFile(row: row, url: url, kept: kept, stamp: QuickFileStamp(of: url), printBefore: print)
                guard let now = file.print, !row.allPrints.contains(now) else { return nil }
                return file
            }
            if !made.isEmpty { recorded += try record(made, ofBook: bookId).recorded.count }
        }
        return recorded
    }

    /// The name of the file an original was kept of; nil for a name that is not an original's.
    private static func nameBeforeKeeping(_ name: String) -> String? {
        guard let mark = name.range(of: BookScanner.originalMark, options: .backwards) else { return nil }
        return name.replacingCharacters(in: mark, with: ".")
    }
}

extension BookFile {
    /// The row of a file that was re-encoded. What reading and hearing it found is of the
    /// file it was, and so is its measured length; its print then joins its earlier ones. Only
    /// what was filled with silence goes over.
    ///
    /// - Parameters:
    ///   - before: The print of the file as it was right before; nil when it could not be read.
    ///   - now: The print of the new file; nil when it is still to be worked out.
    ///   - stamp: The size and date of the new file.
    fileprivate mutating func noteReencoded(from before: String?, to now: String?, stamp: QuickFileStamp?) {
        // The words that silence stands for are lost in the new file too, at the same times. A
        // file that could not be read is not known to be another.
        let filled = before == nil ? checked?.filled : filled(in: nil, print: before)
        checked = nil
        if let filled {
            // Nothing else is known of it: it has still to be read.
            var known = FileChecked(size: stamp?.size ?? 0, modified: stamp?.modified ?? 0, findings: [])
            known.filled = filled.adding(now)
            checked = known
        }
        lengthMeasured = nil
        if let before, !before.isEmpty, before != contentPrint {
            // An original put back by hand, that no check has met yet; or no print was kept.
            if (contentPrint ?? "").isEmpty || earlierPrints.contains(before) {
                restorePrint(to: before)
            } else {
                // It was another file already. Its print stays, so that this is still found.
                return
            }
        }
        replacePrint(with: now ?? "")
        if now == nil { contentPrint = nil }
    }
}

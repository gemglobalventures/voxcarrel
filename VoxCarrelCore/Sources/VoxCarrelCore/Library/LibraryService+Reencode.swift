import BookMend
import Foundation

/// What re-encoding the files of a book that differ in format came to. Each file is named
/// by its row as it is afterwards.
public struct ReencodeReport: Sendable {
    /// The files that were re-encoded.
    public var reencoded: [Int64] = []
    /// The files that differ and were not, each with why.
    public var refused: [(Int64, String)] = []
    /// The files as they were before, where they are still beside the new ones: the Trash
    /// would not take one, or the new file was not at its name.
    public var keptAt: [URL] = []

    public init() {}
}

/// A file BookMend has just put a re-encoded one in place of.
private struct ReencodedFile {
    /// Its row as it was when the re-encode began.
    let row: BookFile
    let url: URL
    /// The file as it was before.
    let kept: URL
    /// The size and date of the new file, and its print; nil when they could not be read.
    let stamp: QuickFileStamp?
    let print: String?
    /// The print of the file as it was.
    let printBefore: String?

    init(row: BookFile, url: URL, kept: URL) {
        self.row = row
        self.url = url
        self.kept = kept
        stamp = QuickFileStamp(of: url)
        print = (try? ContentPrint.ofAudio(url)) ?? nil
        printBefore = (try? ContentPrint.ofAudio(kept)) ?? nil
    }

    /// Whether the new file is at its name, as it was made.
    var isInPlace: Bool {
        guard let stamp, LibraryService.isFile(at: url) else { return false }
        return QuickFileStamp(of: url)?.isSame(size: stamp.size, modified: stamp.modified) ?? false
    }
}

extension LibraryService {
    /// Re-encodes the audio of a book that is not all of one format: in a book in parts,
    /// each part that differs from most of it (`Mender.reencodeParts`), and the book's own
    /// files only; a single file that holds more than one format, whole. A little quality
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
    /// Not undoable through VoxCarrel. If the journal holds an operation that involved this
    /// book, that one and those before it can no longer be undone and are forgotten. The way
    /// back is by hand: the file from the Trash is put in the new one's place, and Check Files
    /// knows it again by its print.
    ///
    /// Blocks for the whole encode, and cannot be stopped: to be called from a plain thread,
    /// never from an actor or a task.
    public func reencodeMixed(bookId: Int64) throws -> ReencodeReport {
        try refuseWhileLayoutChangeIsInterrupted()
        var report = ReencodeReport()
        let (layout, refused) = try filesToReencode(bookId)
        guard let layout else {
            report.refused = refused
            return report
        }
        let outcome = try reencode(layout, dryRun: false)
        report.refused = outcome.refused.compactMap { index, why in layout.files[index].id.map { ($0, why) } }
        guard !outcome.made.isEmpty else { return report }

        let made = outcome.made.map { index, kept in
            ReencodedFile(
                row: layout.files[index], url: layout.urls[index], kept: kept ?? Reencode.keptURL(for: layout.urls[index]))
        }
        let recorded: Set<String>
        do { recorded = try record(made, ofBook: bookId) } catch { try putBack(made, after: error) }

        // The new files are the book's now, and nothing from here on fails the call.
        for file in made {
            guard recorded.contains(file.row.path), file.print != nil, file.isInPlace else {
                report.keptAt.append(file.kept)
                continue
            }
            do { try trashItem(file.kept) } catch { report.keptAt.append(file.kept) }
        }
        // The commit wrote the book's rows afresh, under new ids.
        let now = Dictionary(
            ((try? store.files(bookId: bookId)) ?? []).map { ($0.path, $0.id) }, uniquingKeysWith: { first, _ in first })
        func current(_ file: BookFile) -> Int64? { (now[file.path] ?? nil) ?? file.id }
        report.reencoded = made.compactMap { current($0.row) }
        report.refused = outcome.refused.compactMap { index, why in current(layout.files[index]).map { ($0, why) } }
        return report
    }

    /// What `reencodeMixed` would do, with nothing changed: the files it would re-encode, and
    /// those that differ and would be refused, each with why.
    public func reencodePlan(bookId: Int64) throws -> (files: [Int64], refused: [(Int64, String)]) {
        let (layout, refused) = try filesToReencode(bookId)
        guard let layout else { return ([], refused) }
        let outcome = try reencode(layout, dryRun: true)
        return (
            outcome.made.compactMap { layout.files[$0.index].id },
            outcome.refused.compactMap { index, why in layout.files[index].id.map { ($0, why) } })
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

    /// Has BookMend re-encode what differs, or say what it would. Files are named by their
    /// place in `layout`.
    /// - Throws: Only when no file was changed.
    private func reencode(
        _ layout: PartsLayout, dryRun: Bool
    ) throws -> (made: [(index: Int, kept: URL?)], refused: [(index: Int, reason: String)]) {
        do {
            if layout.files.count == 1 {
                // A name that is not there: without one BookMend looks for an undo file beside the book.
                let noUndoFile = FileManager.default.temporaryDirectory
                    .appendingPathComponent("voxcarrel-\(UUID().uuidString).bookmend-undo.json")
                let outcome = try Mender.mend(layout.urls[0], only: [.reencode], dryRun: dryRun, undoFile: noUndoFile)
                // What is said of the new file beside that is for the next Check Files to find.
                if outcome.mended.contains(.mixedFormats) { return ([(0, outcome.kept)], []) }
                return ([], outcome.refused.map { (0, whyNotReencoded($0.1, layout.urls[0])) })
            }
            let outcome = try Mender.reencodeParts(of: BookMend.Book(root: layout.root, files: layout.urls), dryRun: dryRun)
            let places = Dictionary(layout.paths.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            let made = outcome.reencoded.compactMap { part in places[part.name].map { (index: $0, kept: part.kept) } }
            let done = Set(made.map(\.index))
            let refused = outcome.refused.compactMap { part -> (index: Int, reason: String)? in
                guard let index = places[part.name] else { return nil }
                // One that was re-encoded is here too where it differs still, or could not be
                // looked at once more: that is for the next Check Files.
                if done.contains(index), part.reason != AudioFaults.stillDiffers { return nil }
                return (index, whyNotReencoded(part.reason, layout.urls[index]))
            }
            return (made, refused)
        } catch let refused as Reencode.Refused {
            // Said of the part the others were to be made like.
            return ([], layout.files.indices.map { ($0, AudioFaults.plainReencodeRefusal(refused.reason)) })
        } catch PartsError.failed {
            // A link or a hidden file is among them.
            return ([], layout.files.indices.map { ($0, MendReason.notHandled) })
        } catch {
            throw Self.plainMendError(error)
        }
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
    /// - Returns: The paths of those recorded. One that is no longer the book's is not.
    private func record(_ made: [ReencodedFile], ofBook bookId: Int64) throws -> Set<String> {
        guard let book = try store.book(id: bookId) else { throw LibraryError.bookNotFound(bookId) }
        var rows = try store.files(bookId: bookId)
        var recorded = Set<String>()
        for file in made {
            guard let index = rows.firstIndex(where: { $0.path == file.row.path }) else { continue }
            rows[index].noteReencoded(from: file.printBefore, to: file.print)
            recorded.insert(file.row.path)
        }
        guard !recorded.isEmpty else { return [] }
        // The formats are not what they were when the files were compared: nothing is said
        // of them until the next Check Files compares them again.
        for index in rows.indices {
            guard var checked = rows[index].checked, checked.partsKey != nil else { continue }
            checked.setParts(checked.findings.filter { $0.fault.isFoundAcrossParts && $0.fault != .mixedFormats }, key: nil)
            rows[index].checked = checked
        }
        var change = LibraryChange()
        change.writes = [.init(book: book, files: rows)]
        change.cutsJournalThrough = try newestBatchInvolving(bookId: bookId, files: rows.map { store.url(for: $0) })
        try beforeCommit?()
        try store.apply(change)
        if change.cutsJournalThrough != nil { forgetUndoData() }
        return recorded
    }

    /// Puts each file back as it was, as the catalogue could not be written, and throws
    /// `error`. One whose new file is not at its name, but something else, is left, and named
    /// with where the file as it was is.
    private func putBack(_ made: [ReencodedFile], after error: Error) throws -> Never {
        var stranded: [String] = []
        for file in made.reversed() {
            var info = stat()
            let isFree = lstat(file.url.path, &info) != 0 && errno == ENOENT
            do {
                guard file.isInPlace || isFree else { throw CocoaError(.fileWriteFileExists) }
                try Reencode.revert(file.url)
            } catch {
                stranded.append(
                    "\(file.url.path) (re-encoded; the file as it was is in the same folder, as \"\(file.kept.lastPathComponent)\")")
            }
        }
        guard !stranded.isEmpty else { throw error }
        throw LibraryError.rollbackIncomplete(cause: Self.describe(error), stranded: stranded)
    }

    /// Records the files whose re-encode was cut short once the new file was in place and
    /// before the catalogue was written: the new file would otherwise be found to have changed
    /// for good. Only a file is taken for one whose print the catalogue has in the original
    /// left beside it, and not in the file at its name. No file is changed.
    ///
    /// - Parameters:
    ///   - originals: The originals found in the library.
    ///   - files: The rows of every book.
    ///   - comparable: A path as one string, however it is spelt.
    func recordInterruptedReencodes(
        _ originals: [URL], files: [Int64?: [BookFile]], comparable: (URL) -> String
    ) throws {
        guard !originals.isEmpty else { return }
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
                let file = ReencodedFile(row: row, url: url, kept: kept)
                guard file.printBefore == print, let now = file.print, !row.allPrints.contains(now) else { return nil }
                return file
            }
            if !made.isEmpty { _ = try record(made, ofBook: bookId) }
        }
    }

    /// The name of the file an original was kept of; nil for a name that is not an original's.
    private static func nameBeforeKeeping(_ name: String) -> String? {
        guard let mark = name.range(of: BookScanner.originalMark, options: .backwards) else { return nil }
        return name.replacingCharacters(in: mark, with: ".")
    }
}

extension BookFile {
    /// The row of a file that was re-encoded. What reading and hearing it found is of the
    /// file it was, and so is its measured length; its print then joins its earlier ones.
    ///
    /// - Parameters:
    ///   - before: The print of the file as it was right before; nil when it could not be read.
    ///   - now: The print of the new file; nil when it is still to be worked out.
    fileprivate mutating func noteReencoded(from before: String?, to now: String?) {
        checked = nil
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

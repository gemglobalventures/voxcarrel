import Foundation

/// What a pass over the library's files came to.
public struct FileCheckReport: Equatable, Sendable {
    /// Files opened and read this time.
    public var read = 0
    /// Files left alone because they are as they were when last read.
    public var unchanged = 0
    /// Files that could not be looked at: not there, or on a drive that is away.
    public var away = 0
    /// Books with at least one fault, among all files read now or before.
    public var booksWithFaults: [Int64] = []
    /// True when the pass was stopped before every file had been looked at.
    public var stopped = false

    public init() {}
}

extension LibraryService {
    /// True for a file the check reads: audio, and ebooks that are EPUBs.
    static func isChecked(_ file: BookFile) -> Bool {
        switch file.role {
        case .audio: [.m4b, .m4a, .mp3].contains(file.format)
        case .ebook: file.format == .epub
        default: false
        }
    }

    /// Opens every audio file and EPUB of the library, or of the books named, and
    /// records what is wrong with each (`BookFile.checked`). A file read before and
    /// not changed since is not read again unless `again` is true or what was found is
    /// `isOutOfDate`. Nothing is changed
    /// but that record; the files are only read.
    ///
    /// What was found is kept a file at a time, so a pass that is stopped loses
    /// nothing and the next one goes on from where it was.
    ///
    /// - Parameters:
    ///   - progress: Called before each file is read with how many have been dealt
    ///     with, how many there are, and the file's name. Comparing the files of a book
    ///     in parts counts as one more, with the name of the book's folder.
    ///   - isCancelled: Asked before each file, and before the files of a book in parts
    ///     are compared; once true the pass stops.
    @discardableResult
    public func checkFiles(
        of bookIds: Set<Int64>? = nil, again: Bool = false,
        progress: (Int, Int, String) -> Void = { _, _, _ in },
        isCancelled: () -> Bool = { false }
    ) throws -> FileCheckReport {
        let files = try store.allFiles().filter { file in
            guard let id = file.bookId, Self.isChecked(file) else { return false }
            return bookIds?.contains(id) ?? true
        }
        // Grouped once: the files come ordered by book, and by position within it.
        var books: [[BookFile]] = []
        for file in files {
            if let last = books.last?.first, last.bookId == file.bookId {
                books[books.count - 1].append(file)
            } else {
                books.append([file])
            }
        }
        // Comparing the files of a book in parts is a step of its own.
        let total = files.count + books.filter { Self.partsAreCompared($0.filter { $0.role == .audio }) }.count

        var report = FileCheckReport()
        var faulty: Set<Int64> = []
        var pending: [Int64: FileChecked?] = [:]
        func keep(_ checked: FileChecked, for fileId: Int64) throws {
            pending[fileId] = checked
            if pending.count >= 20 {
                try store.setChecked(pending)
                pending = [:]
            }
        }
        var done = 0
        for book in books {
            let audio = book.filter { $0.role == .audio }
            // What is known now of each file of the book that could be looked at.
            var known: [Int64: FileChecked] = [:]
            for file in book {
                if isCancelled() {
                    report.stopped = true
                    break
                }
                defer { done += 1 }
                guard let fileId = file.id else { continue }
                let url = store.url(for: file)
                guard let stamp = QuickFileStamp(of: url) else {
                    report.away += 1
                    continue
                }
                if !again, let before = file.checked, before.describes(stamp), !before.isOutOfDate,
                   file.role != .audio || before.audioChecks == FileChecked.currentAudioChecks {
                    report.unchanged += 1
                    known[fileId] = before
                    continue
                }
                progress(done, total, url.lastPathComponent)
                var findings: [FileFinding]
                if file.role == .audio {
                    do {
                        findings = try checkAudio(url, audio.count == 1, file.contentPrint, metadataIO)
                        // A file it was before, put back by hand, is known by its print then.
                        if !file.earlierPrints.isEmpty, findings.contains(where: { $0.fault == .changed }),
                           let print = try ContentPrint.ofAudio(url), file.earlierPrints.contains(print) {
                            try store.restorePrint(ofFile: fileId, to: print)
                            findings.removeAll { $0.fault == .changed }
                        }
                    } catch {
                        // It could not be read now: what was known of it stays, and it
                        // is tried again next time.
                        report.away += 1
                        continue
                    }
                } else {
                    var found = EpubCheck.findings(for: url)
                    if let print = file.contentPrint, !print.isEmpty, !found.contains(where: { $0.fault == .damaged }),
                       let now = ContentPrint.of(url), now != print {
                        found.append(FileFinding(.changed))
                    }
                    findings = found
                }
                // The stamp is the one from before the reading: a file replaced meanwhile
                // does not match it, and is read again next time.
                var checked = FileChecked(
                    size: stamp.size, modified: stamp.modified, findings: findings,
                    audioChecks: file.role == .audio ? FileChecked.currentAudioChecks : nil)
                // What comparing the book's files found stays until they are compared again.
                if let before = file.checked {
                    checked.setParts(before.findings.filter { $0.fault.isFoundAcrossParts }, key: before.partsKey)
                    // What a listen found stays while the file is the one listened to.
                    if let listen = before.listen, listen.describes(stamp) { checked.listen = listen }
                    // And what was filled with silence, while that is in the file.
                    checked.filled = filledStill(file, stamp)
                }
                known[fileId] = checked
                report.read += 1
                try keep(checked, for: fileId)
            }
            let comparing = Self.partsAreCompared(audio)
            if comparing, !report.stopped, isCancelled() { report.stopped = true }
            if !report.stopped {
                var settled: [Int64: FileChecked] = [:]
                do {
                    settled = try settleParts(of: audio, known: known, again: again) { progress(done, total, $0) }
                } catch {
                    // A part went out of reach, or an earlier mend of the parts did not
                    // finish: what was found stays, and the files are compared next time.
                    report.away += 1
                    if let holder = audio.first?.id, var first = known[holder], first.partsKey != nil {
                        first.setParts(first.findings.filter { $0.fault.isFoundAcrossParts }, key: nil)
                        settled[holder] = first
                    }
                }
                for (fileId, checked) in settled {
                    known[fileId] = checked
                    try keep(checked, for: fileId)
                }
                if comparing { done += 1 }
            }
            if let id = book.first?.bookId, known.values.contains(where: { $0.allFindings.contains { !$0.fault.isOnlyNoted } }) {
                faulty.insert(id)
            }
            if report.stopped { break }
        }
        try store.setChecked(pending)
        report.booksWithFaults = faulty.sorted()
        return report
    }

    /// What reading a book's files and listening to them found, a file at a time, in the files'
    /// own order. Files with nothing found, and files not read, are left out.
    public func fileFindings(ofBook bookId: Int64) throws -> [(file: BookFile, findings: [FileFinding])] {
        try store.files(bookId: bookId).compactMap { file in
            guard let findings = file.checked?.allFindings, !findings.isEmpty else { return nil }
            return (file, findings)
        }
    }
}

/// What mending an ebook came to.
public struct EbookRepairReport: Equatable, Sendable {
    public var mended: [FileFinding]
    public var remaining: [FileFinding]
    /// Where the file as it was is kept when it could not be sent to the Trash; nil
    /// when it is in the Trash.
    public var keptAt: URL?

    public init(mended: [FileFinding], remaining: [FileFinding], keptAt: URL?) {
        self.mended = mended
        self.remaining = remaining
        self.keptAt = keptAt
    }
}

extension LibraryService {
    /// Whether a file is an EPUB with something found that can be mended safely, and
    /// in a book whose files are the library's to change.
    public func canRepairEbook(_ file: BookFile) -> Bool {
        file.format == .epub && file.role == .ebook && EpubRepair.canMend(file.checked?.findings ?? [])
    }

    /// Mends what can be mended safely in one EPUB (`EpubRepair`): nothing a reader
    /// sees is changed. The file as it was goes to the Trash, so it can be had back.
    /// What is found afterwards is recorded in place of what was found before.
    ///
    /// Not undone by Undo. A book kept where its files are is not touched.
    public func repairEbook(fileId: Int64) throws -> EbookRepairReport {
        try refuseWhileLayoutChangeIsInterrupted()
        let work = try startWork()
        defer { withExtendedLifetime(work) {} }
        guard let file = try store.file(id: fileId), let bookId = file.bookId else { throw LibraryError.fileNotFound(fileId) }
        guard let book = try store.book(id: bookId) else { throw LibraryError.bookNotFound(bookId) }
        guard file.format == .epub, !book.keptOutside else { throw EpubRepair.Failure.leftAlone }
        let url = store.url(for: file)

        // The file as it is, kept aside under its own name until the mending is done.
        let aside = FileManager.default.temporaryDirectory
            .appendingPathComponent("voxcarrel-before-repair-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        let kept = aside.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.copyFile(at: url, to: kept)

        let outcome: EpubRepair.Outcome
        do {
            outcome = try EpubRepair.repair(url)
        } catch {
            try? FileManager.default.removeItem(at: aside)
            throw error
        }
        var report = EbookRepairReport(mended: outcome.mended, remaining: outcome.remaining, keptAt: nil)
        do {
            try trashItem(kept)
            try? FileManager.default.removeItem(at: aside)
        } catch {
            report.keptAt = kept
        }
        // The Finder's files, when they were dropped, were counted in the print.
        if let print = file.contentPrint, !print.isEmpty, let now = ContentPrint.of(url), now != print {
            try store.setContentPrint(now, forFile: fileId)
        }
        try store.setChecked([fileId: FileChecked(fileAt: url, findings: outcome.remaining)])
        return report
    }
}

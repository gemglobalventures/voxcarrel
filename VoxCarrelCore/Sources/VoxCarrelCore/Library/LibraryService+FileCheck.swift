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
    ///     with, how many there are, and the file's name.
    ///   - isCancelled: Asked before each file; once true the pass stops.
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
        var audioCount: [Int64: Int] = [:]
        for file in files where file.role == .audio { audioCount[file.bookId ?? 0, default: 0] += 1 }

        var report = FileCheckReport()
        var faulty: Set<Int64> = []
        var pending: [Int64: FileChecked?] = [:]
        func note(_ file: BookFile, _ checked: FileChecked?) {
            if let id = file.bookId, checked?.findings.contains(where: { !$0.fault.isOnlyNoted }) == true { faulty.insert(id) }
        }
        for (index, file) in files.enumerated() {
            if isCancelled() {
                report.stopped = true
                break
            }
            guard let fileId = file.id else { continue }
            let url = store.url(for: file)
            guard QuickFileStamp(of: url) != nil else {
                report.away += 1
                continue
            }
            if !again, let known = file.checked, known.describes(fileAt: url), !known.isOutOfDate {
                report.unchanged += 1
                note(file, known)
                continue
            }
            progress(index, files.count, url.lastPathComponent)
            let findings: [FileFinding]
            if file.role == .audio {
                findings = AudioFileCheck.findings(
                    for: url, aloneInBook: audioCount[file.bookId ?? 0] == 1, arrivedWith: file.contentPrint, reader: metadataIO)
            } else {
                var found = EpubCheck.findings(for: url)
                if let print = file.contentPrint, !print.isEmpty, !found.contains(where: { $0.fault == .damaged }),
                   let now = ContentPrint.of(url), now != print {
                    found.append(FileFinding(.changed))
                }
                findings = found
            }
            // The stamp is taken after the reading: a file that changed meanwhile is
            // read again next time.
            let checked = FileChecked(fileAt: url, findings: findings)
            pending[fileId] = checked
            note(file, checked)
            report.read += 1
            if pending.count >= 20 {
                try store.setChecked(pending)
                pending = [:]
            }
        }
        try store.setChecked(pending)
        report.booksWithFaults = faulty.sorted()
        return report
    }

    /// What reading a book's files through found, a file at a time, in the files'
    /// own order. Files with nothing found, and files not read, are left out.
    public func fileFindings(ofBook bookId: Int64) throws -> [(file: BookFile, findings: [FileFinding])] {
        try store.files(bookId: bookId).compactMap { file in
            guard let findings = file.checked?.findings, !findings.isEmpty else { return nil }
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

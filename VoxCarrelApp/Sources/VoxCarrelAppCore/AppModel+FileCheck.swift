import Foundation
import os
import VoxCarrelCore

// Check Files: every audio file and EPUB of the library opened and read, and what is
// wrong with each said. Nothing is changed but the record of what was found. What it
// finds is listed under Tidy, and beside each file in a book's details.

/// The words of Check Files.
public enum FileCheckText {
    public static let menuTitle = "Check Files…"
    public static let stop = "Stop"

    /// "Checking files: 12 of 197…"
    static func progress(_ done: Int, of total: Int) -> String {
        "Checking files: \(done + 1) of \(total)…"
    }

    static let startingLabel = "Checking files…"

    public static let repairTitle = "Repair"
    public static let repairHelp = "Mends what can be mended without changing anything a reader sees. The file as it is now goes to the Trash, or stays beside the new one where the drive has none."
    static let repairingLabel = "Repairing the ebook…"

    /// What is said when one ebook has been mended.
    static func repaired(_ report: EbookRepairReport) -> String {
        var parts: [String] = []
        if report.mended.isEmpty {
            parts.append("Nothing in this ebook could be mended safely.")
        } else {
            parts.append("Mended: " + report.mended.map { mendedName($0.fault) }.joined(separator: ", ") + ". No page, picture or style was changed.")
        }
        if !report.remaining.isEmpty {
            parts.append(report.remaining.count == 1
                ? "One thing found is left as it was, because mending it could change what a reader sees or is yours to decide."
                : "\(report.remaining.count) things found are left as they were, because mending them could change what a reader sees or is yours to decide.")
        }
        if let kept = report.keptAt {
            parts.append("The file as it was could not be sent to the Trash, and is at \(kept.path).")
        } else {
            parts.append("The file as it was is in the Trash.")
        }
        return parts.joined(separator: " ")
    }

    /// What was mended, as part of a list.
    static func mendedName(_ fault: FileFault) -> String {
        switch fault {
        case .packaging: "how it is packed"
        case .unlistedFiles: "files missing from its list"
        case .missingFiles: "files its list named that were not there"
        case .details: "details every EPUB must state"
        case .fileTypes: "the kinds its files are declared as"
        case .contents: "its contents list"
        default: fault.rawValue
        }
    }

    /// Why an ebook was not mended.
    static func notRepaired(_ failure: EpubRepair.Failure) -> String {
        switch failure {
        case .nothingToMend: "Nothing in this ebook can be mended safely. The file is as it was."
        case .leftAlone: "This ebook is damaged, protected, or kept outside the library folder, and is left as it is."
        case .notAsExpected(let why): "The mended copy was not right (\(why)), so it was thrown away. The file is as it was."
        }
    }

    /// What is said when the check ends.
    static func outcome(_ report: FileCheckReport) -> String {
        var parts: [String] = []
        let looked = report.read + report.unchanged
        if report.stopped {
            parts.append("Stopped. \(counted(looked, "file")) checked so far; the rest will be checked next time.")
        } else if report.read == 0, report.unchanged > 0 {
            parts.append("\(counted(looked, "file")) checked. None has changed since it was last checked.")
        } else if report.unchanged > 0 {
            parts.append("\(counted(looked, "file")) checked: \(report.read) read now, and \(report.unchanged) not changed since last time.")
        } else {
            parts.append("\(counted(looked, "file")) checked.")
        }
        if report.away > 0 {
            parts.append(report.away == 1
                ? "One file could not be reached and was passed over."
                : "\(report.away) files could not be reached and were passed over.")
        }
        switch report.booksWithFaults.count {
        case 0: if looked > 0 { parts.append("Nothing wrong was found.") }
        case 1: parts.append("Something is wrong with a file of one book. \(listedUnderTidy(books: 1))")
        case let books: parts.append("Something is wrong with files of \(books) books. \(listedUnderTidy(books: books))")
        }
        return parts.joined(separator: " ")
    }

    /// Where the books with something wrong are to be found.
    static func listedUnderTidy(books: Int) -> String {
        books == 1
            ? "It is listed under Tidy in the sidebar, and its details say what was found."
            : "They are listed under Tidy in the sidebar, and each book's details say what was found."
    }

    private static func counted(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }

    /// Where a file's sound is damaged, and how much of it.
    private static func soundDamaged(_ finding: FileFinding, chapters: [Chapter]) -> String {
        guard let damage = DamageInWords(finding, chapters: chapters) else {
            return "Some of the sound in this file is damaged. Players may freeze or stop there."
        }
        return "\(damage.seconds) of sound \(damage.isOne ? "is" : "are") damaged at \(damage.time)\(damage.chapter.map { ", in \($0)" } ?? "")"
            + "\(damage.others.map { " and in \($0)" } ?? ""). Players may freeze or stop there."
            + (finding.worthReplacing == true ? " So much is damaged that this copy is worth replacing." : "")
    }

    /// What is said of damaged sound that is silence now, with nothing left to mend: where it is,
    /// and that its words are still lost.
    public static func filledWithSilence(_ finding: FileFinding, chapters: [Chapter] = []) -> String {
        guard let damage = DamageInWords(finding, chapters: chapters) else {
            return "Some damaged sound in this file was filled with silence."
        }
        let place = damage.time + (damage.chapter.map { ", in \($0)," } ?? "") + (damage.others.map { " and in \($0)" } ?? "")
        let worth = finding.worthReplacing == true
        // Under 5 seconds in all is a few words, as BookMend counts it.
        let isShort = damage.length < 5
        return "\(damage.seconds) of damaged sound at \(place) \(damage.isOne ? "was" : "were") filled with silence. "
            + (isShort ? "A few words are lost" : "A sentence or more is lost")
            + (isShort && worth ? " in each" : "")
            + (isShort && !worth ? "." : ", so another copy would be better" + (worth ? ": this one is worth replacing." : "."))
    }

    /// How much sound is damaged and where, in the words both of the above are made of.
    private struct DamageInWords {
        var length: Double
        /// "Less than a second", "About 12 seconds"
        var seconds: String
        var isOne: Bool
        /// Where the first of it is, and the chapter that is in, where that is known.
        var time: String
        var chapter: String?
        /// "1 other place", "2 other places"; nil where there is no other.
        var others: String?

        /// Nil for damage that says no places.
        init?(_ finding: FileFinding, chapters: [Chapter]) {
            guard let spans = finding.spans, let first = spans.first else { return nil }
            length = finding.allSeconds ?? spans.reduce(0) { $0 + $1.end - $1.start }
            let whole = Int(length.rounded())
            isOne = whole <= 1
            seconds = length < 1 ? "Less than a second" : whole == 1 ? "About 1 second" : "About \(whole) seconds"
            let start = Int(max(0, first.start))
            time = String(format: "%d:%02d:%02d", start / 3600, start % 3600 / 60, start % 60)
            chapter = chapters.lastIndex { $0.start <= first.start }.map { ChapterLine.lines(chapters)[$0].title }
            let more = (finding.allStretches ?? spans.count) - 1
            others = more == 0 ? nil : more == 1 ? "1 other place" : "\(more) other places"
        }
    }

    /// A finding as a sentence: what is wrong, and what it breaks.
    ///
    /// - Parameter chapters: The chapters of the file, where they are known.
    public static func sentence(_ finding: FileFinding, chapters: [Chapter] = []) -> String {
        // A detail is either names or a sentence; either way it is said without its
        // own full stop, and given one here.
        var detail = (finding.detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        while detail.hasSuffix(".") { detail.removeLast() }
        func naming(_ text: String) -> String { detail.isEmpty ? text + "." : text + ": " + detail + "." }
        func saying(_ fallback: String, then consequence: String) -> String {
            (detail.isEmpty ? fallback : detail) + ". " + consequence
        }
        switch finding.fault {
        case .unreadable: return "This file cannot be read as the kind of file its name says it is. It will not play or open."
        case .changed: return "What this file holds is not what it held when it came into the library."
        case .cutShort: return "The end of this file is missing. It will stop early, or not play at all."
        case .empty: return "This file holds no sound."
        case .tooSmall: return "This file is far smaller than sound of the length it states can be. It may not play."
        case .noChapters: return "This audiobook is one file with no chapters."
        case .indexAtEnd: return "This file's index is at its end, so players that stream it must fetch the whole file first."
        case .wrongLength: return "The length written in this file is not the length of its sound, so players show the wrong time."
        case .chaptersDisagree: return "Its two chapter lists disagree, so players show different chapters."
        case .chaptersBroken: return naming("Its chapter list is broken")
        case .partMissing: return naming("A part of this book seems to be missing")
        case .partDuplicated: return naming("One part of this book is here twice")
        case .partsOrder: return "The parts of this book are not in the same order by name and by track number."
        case .mixedFormats: return naming("The sound of this book is not all one format, so some players go silent at the change")
        case .soundDamaged: return soundDamaged(finding, chapters: chapters)
        case .damaged: return naming("This EPUB is damaged and may not open")
        case .packaging: return saying("It is packed wrongly", then: "Strict readers refuse a book packed this way.")
        case .unlistedFiles: return naming("Holds files its own list does not name, which stricter readers and shops refuse")
        case .missingFiles: return naming("Its list names files that are not in it, so pages or pictures may be missing")
        case .contents: return saying("Its contents list is at fault", then: "Some readers will show no contents list for it.")
        case .cover: return saying("Its cover is declared wrongly", then: "A reader's shelf may show no cover.")
        case .details: return saying("It lacks details every EPUB must state", then: "Shops and some readers refuse a book without them.")
        case .encoding: return naming("Pages that do not say how their letters are written down, so accented letters may come out wrong")
        case .fileTypes: return naming("Files declared as a kind they are not, or listed twice, which a reader may skip")
        case .protected: return "This EPUB is protected against copying. It is left as it is, and was not checked further."
        case .fixedLayout: return "This EPUB's pages are laid out as fixed pages. It was not checked further."
        }
    }
}

extension AppModel {
    /// Whether the files can be checked: as for the library's own check.
    public var canCheckFiles: Bool {
        canCheckLibraryNow && !libraryIsAway
    }

    /// Whether an ebook can be mended now: nothing else is running.
    public var canRepairEbooks: Bool {
        isLibraryOpen && busyLabel == nil && review == nil && !hasUnsavedChanges && !libraryIsAway
    }

    /// The Repair button beside an EPUB with something found that can be mended.
    public func repairEbook(fileId: Int64) async {
        guard canRepairEbooks, let worker = await begin(FileCheckText.repairingLabel) else { return }
        do {
            let report = try await worker.repairEbook(fileId: fileId)
            await finish()
            alert = FileCheckText.repaired(report)
        } catch let failure as EpubRepair.Failure {
            await finish()
            alert = FileCheckText.notRepaired(failure)
        } catch {
            show(error)
            await finish()
        }
    }

    /// Library > Check Files…: reads every audio file and EPUB that has changed since
    /// it was last read (all of them the first time), and says what it came to. It can
    /// be stopped from the progress sheet, and keeps what it had found.
    ///
    /// - Parameter again: True to read every file whether or not it has changed.
    public func checkFiles(again: Bool = false) async {
        guard canCheckFiles, let worker = await begin(FileCheckText.startingLabel) else { return }
        let stop = OSAllocatedUnfairLock(initialState: false)
        fileCheckStop = stop
        isCheckingFiles = true
        defer {
            isCheckingFiles = false
            fileCheckStop = nil
        }
        do {
            let report = try await worker.checkFiles(
                again: again,
                progress: { [weak self] done, total, _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.isCheckingFiles else { return }
                        self.busyLabel = FileCheckText.progress(done, of: total)
                    }
                },
                isCancelled: { stop.withLock { $0 } })
            await finish()
            alert = FileCheckText.outcome(report)
        } catch {
            show(error)
            await finish()
        }
    }

    // MARK: Listening through a book

    /// Whether the books can be listened to for damage here.
    public var mendsAudio: Bool { extensions.entitlements.isUnlocked(.mendAudio) }

    /// The menu item's title, marked as Pro's where it is not unlocked.
    public var listenThroughTitle: String { MendText.listenTitle(unlocked: mendsAudio) }

    /// Book > Listen Through for Damage: decodes every second of the books' audio, says
    /// what it came to, and keeps what it found. No file is changed, so it is for books
    /// kept outside the library too. It can be stopped from the progress sheet. In the
    /// free app it only says what it is part of.
    public func listenThrough(for books: Set<Int64>) async {
        guard commands(for: books).listenThrough else { return }
        guard mendsAudio else {
            alert = MendText.lockedListen
            return
        }
        // Books owned elsewhere as audiobooks have no file to listen to.
        let withFiles = Set(rows.filter(\.hasAudioFiles).map(\.id))
        let ids = ordered(books).filter(withFiles.contains)
        let stop = OSAllocatedUnfairLock(initialState: false)
        var reports: [ListenReport] = []
        var failed = false
        await perform(MendText.listening(0, book: 0, of: ids.count)) { worker in
            fileCheckStop = stop
            isCheckingFiles = true
            defer {
                isCheckingFiles = false
                fileCheckStop = nil
            }
            failed = true
            for (index, id) in ids.enumerated() {
                if stop.withLock({ $0 }) { break }
                reports.append(try await worker.listenThrough(
                    bookId: id,
                    progress: { [weak self] done in
                        Task { @MainActor [weak self] in
                            guard let self, self.isCheckingFiles else { return }
                            self.busyLabel = MendText.listening(done, book: index, of: ids.count)
                        }
                    },
                    isCancelled: { stop.withLock { $0 } }))
            }
            failed = false
        }
        // An error has been shown already.
        if !failed, !ids.isEmpty { alert = MendText.listened(reports, stopped: stop.withLock { $0 }) }
    }
}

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
        case 1: parts.append("Something is wrong with a file of one book. It is listed under Tidy in the sidebar, and its details say what was found.")
        default: parts.append("Something is wrong with files of \(report.booksWithFaults.count) books. They are listed under Tidy in the sidebar, and each book's details say what was found.")
        }
        return parts.joined(separator: " ")
    }

    private static func counted(_ count: Int, _ noun: String) -> String {
        count == 1 ? "1 \(noun)" : "\(count) \(noun)s"
    }

    /// A finding as a sentence: what is wrong, and what it breaks.
    public static func sentence(_ finding: FileFinding) -> String {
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
}

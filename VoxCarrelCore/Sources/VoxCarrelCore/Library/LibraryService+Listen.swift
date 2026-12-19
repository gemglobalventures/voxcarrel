import BookMend
import Foundation

/// What listening through a book came to.
public struct ListenReport: Sendable {
    /// Files listened to this time, from start to end.
    public var files = 0
    /// The files with damaged sound, found now or by an earlier listen that still holds.
    public var damaged: [Int64] = []
    /// Files that were not listened to, each with why, as a sentence.
    public var notListened: [(fileId: Int64, reason: String)] = []
    /// True when the book's parts do not fit together, as compared now or by an earlier
    /// listen that still holds.
    public var hasOtherFaults = false
    /// True when it was stopped before every file had been listened to.
    public var stopped = false

    public init() {}
}

/// Why a file was not listened to.
public enum ListenText {
    public static let away = "It could not be read now."
    public static let notSound = "It cannot be read as the kind of file its name says it is."
    public static let notHandled = "Its sound is of a kind that cannot be listened through."
    public static let changed = "It was changed while it was listened to."
    public static let partsAway = "The parts of the book could not be compared, because one could not be read now."
}

/// How a file is listened to, and how BookMend is asked whether the damage found can be
/// replaced with silence (nil when it can). Test seams.
struct ListenSteps {
    var listen: (_ url: URL, _ pace: Pace, _ progress: (Double) -> Void, _ isCancelled: () -> Bool) throws -> ListenResult = {
        try ListenThrough.findings(for: $0, pace: $1, progress: $2, isCancelled: $3)
    }
    var silenceRefused: (_ url: URL, _ listen: ListenResult) throws -> String? = { url, listen in
        // A name that is not there: without one BookMend looks for an undo file beside the book.
        let noUndoFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("voxcarrel-\(UUID().uuidString).bookmend-undo.json")
        let plan = try Mender.mend(url, only: [.silence], dryRun: true, listen: listen, undoFile: noUndoFile)
        return plan.refused.first.map { AudioFaults.plainRefusal($0.1) }
    }
}

extension FileListen {
    /// What a listen to the end found, for the file as it was when it began.
    init(_ result: ListenResult, stamp: QuickFileStamp, silenceRefused: String?) {
        // `fileFindings` judges whether the file is worth replacing by every stretch there is.
        var findings = AudioFaults.fileFindings(result.findings)
        let stretches = result.findings.first { $0.fault == .soundDamaged }?.spans ?? []
        for index in findings.indices where findings[index].fault == .soundDamaged {
            findings[index].spans = stretches.prefix(Self.mostSpans).map {
                FileSpan(start: $0.start, end: $0.end, packets: $0.packets)
            }
            if stretches.count > Self.mostSpans {
                findings[index].allStretches = stretches.count
                findings[index].allSeconds = stretches.reduce(0) { $0 + $1.end - $1.start }
            }
        }
        var ranges: [Range<Int>] = []
        for packet in result.damagedPackets {
            if let last = ranges.last, last.upperBound == packet {
                ranges[ranges.count - 1] = last.lowerBound..<(packet + 1)
            } else {
                ranges.append(packet..<(packet + 1))
            }
        }
        self.init(
            size: stamp.size, modified: stamp.modified, findings: findings, damagedPackets: ranges.count > Self.mostRanges ? nil : ranges,
            silenceRefused: silenceRefused)
    }

    var hasDamage: Bool { findings.contains { $0.fault == .soundDamaged } }

    /// BookMend's own result made again, so that a mend need not listen to the file once
    /// more. Nil when the file is no longer the one listened to, since the damaged pieces
    /// are places in that file and in no other, or when there were too many to keep. Nil
    /// too for pieces no file of this size can have: each is at least a byte of it, and
    /// is there once.
    /// (Beyond `mostSpans` stretches the findings name only the first; every damaged
    /// piece is in `damagedPackets`.)
    public func result(for url: URL) -> ListenResult? {
        guard let damagedPackets, describes(fileAt: url) else { return nil }
        var end = 0
        for range in damagedPackets {
            guard range.lowerBound >= end, range.upperBound <= size else { return nil }
            end = range.upperBound
        }
        let made = findings.compactMap { finding in
            Fault(rawValue: finding.fault.rawValue).map { fault in
                Finding(fault: fault, detail: finding.detail, spans: (finding.spans ?? []).compactMap { span in
                    span.packets.map { BookMend.Span(start: span.start, end: span.end, packets: $0) }
                })
            }
        }
        return ListenResult(findings: made, completed: true, listened: true, damagedPackets: damagedPackets.flatMap { Array($0) })
    }
}

extension LibraryService {
    /// Decodes every second of a book's sound and records where it is damaged
    /// (`FileChecked.listen`). A file listened to before and not changed since is passed
    /// over. No file is changed, so a book kept outside the library is listened to as well.
    ///
    /// What was found is kept a file at a time: a listen that is stopped loses only the
    /// file in hand. A file that cannot be listened to is named in the answer with why,
    /// nothing is recorded of it, and the others go on. When every file has been heard,
    /// the parts of a book with an MP3 are compared, which Check Files leaves to this.
    ///
    /// Blocks while it decodes: seconds to minutes for a long book.
    ///
    /// - Parameters:
    ///   - progress: Called with how much of what is to be listened to has been, from 0 to 1.
    ///   - comparingParts: Called when all has been listened to and the parts are about to
    ///     be compared, which reads them all once more.
    ///   - isCancelled: Asked all through; once true the listen stops.
    @discardableResult
    public func listenThrough(
        bookId: Int64, pace: Pace = .full, progress: (Double) -> Void = { _ in }, comparingParts: () -> Void = {},
        isCancelled: () -> Bool = { false }
    ) throws -> ListenReport {
        guard try store.book(id: bookId) != nil else { throw LibraryError.bookNotFound(bookId) }
        var report = ListenReport()
        var waiting: [(file: BookFile, id: Int64, url: URL, stamp: QuickFileStamp?)] = []
        for file in try store.files(bookId: bookId) where file.role == .audio {
            guard let id = file.id else { continue }
            let url = store.url(for: file)
            let stamp = QuickFileStamp(of: url)
            if let stamp, let listen = file.checked?.listen, listen.describes(stamp) {
                if listen.hasDamage { report.damaged.append(id) }
            } else {
                waiting.append((file, id, url, stamp))
            }
        }
        // A file counts for its size: the parts of a book are seldom of one length.
        let total = Double(max(1, waiting.reduce(0) { $0 + ($1.stamp?.size ?? 0) }))
        var before = 0.0
        for item in waiting {
            if isCancelled() {
                report.stopped = true
                break
            }
            guard let stamp = item.stamp else {
                report.notListened.append((item.id, ListenText.away))
                continue
            }
            let share = Double(stamp.size) / total
            defer { before += share }
            do {
                let result = try listening.listen(item.url, pace, { progress(min(1, before + $0 * share)) }, isCancelled)
                guard result.completed else {
                    report.stopped = true
                    break
                }
                guard result.listened else {
                    report.notListened.append((item.id, ListenText.notHandled))
                    continue
                }
                let refused = result.damagedPackets.isEmpty ? nil : try whySilenceIsRefused(item.url, result)
                let listen = FileListen(result, stamp: stamp, silenceRefused: refused)
                guard let kept = try keep(listen, of: item.file, inBook: bookId) else {
                    report.notListened.append((item.id, ListenText.changed))
                    continue
                }
                report.files += 1
                if listen.hasDamage { report.damaged.append(kept) }
            } catch {
                guard let why = Self.whyNotListened(error) else { throw error }
                report.notListened.append((item.id, why))
            }
        }
        if !report.stopped, report.notListened.isEmpty {
            try comparePartsAfterListen(
                ofBook: bookId, report: &report, comparingParts: comparingParts, isCancelled: isCancelled)
        }
        return report
    }

    /// Why an error kept a file from being listened to; nil for one that says nothing of a file.
    static func whyNotListened(_ error: Error) -> String? {
        switch error {
        case let error as MP4Error: error == .fragmented ? ListenText.notHandled : ListenText.notSound
        case is MP3Error: ListenText.notSound
        case is DecodeError: ListenText.notHandled
        case is POSIXError, is CocoaError: ListenText.away
        default: nil
        }
    }

    /// Asks BookMend whether the damage can be replaced with silence. Throws only when
    /// the file could not be read now: damage that was heard is never left unsaid because
    /// the engine failed to plan its mend.
    func whySilenceIsRefused(_ url: URL, _ result: ListenResult) throws -> String? {
        do {
            return try listening.silenceRefused(url, result)
        } catch let error where error is POSIXError || error is CocoaError {
            throw error
        } catch {
            return AudioFaults.refusedForReasonUnknown
        }
    }

    /// Records a listen on the file it was made of. A save made meanwhile gives a book's
    /// files new rows: it is then the row of the same book at the same path. Either way
    /// the file must still be as it was when the listen began.
    ///
    /// - Returns: The row it was recorded on; nil when it was dropped.
    func keep(_ listen: FileListen, of file: BookFile, inBook bookId: Int64) throws -> Int64? {
        let rows = try store.files(bookId: bookId)
        guard let row = rows.first(where: { $0.id == file.id }) ?? rows.first(where: { $0.path == file.path }),
              let id = row.id, listen.describes(fileAt: store.url(for: row))
        else { return nil }
        try store.changeChecked(ofFiles: [id]) { _, checked in checked = .keeping(listen, with: checked) }
        return id
    }

    /// Compares the files of a book with an MP3 as its parts, unless they are what they
    /// were when last compared, and keeps what is found as Check Files does: on the first
    /// of them (`settleParts`).
    private func comparePartsAfterListen(
        ofBook bookId: Int64, report: inout ListenReport, comparingParts: () -> Void, isCancelled: () -> Bool
    ) throws {
        let audio = try store.files(bookId: bookId).filter { $0.role == .audio }
        guard audio.count >= 2, !Self.partsAreCompared(audio), let holder = audio.first?.id,
              let layout = partsLayout(of: audio)
        else { return }
        // Made before the files are read: one that changes meanwhile does not match it.
        let key = partsKey(layout)
        if let key, let before = audio.first?.checked, key == before.partsKey {
            report.hasOtherFaults = before.findings.contains { $0.fault.isFoundAcrossParts }
            return
        }
        if isCancelled() {
            report.stopped = true
            return
        }
        let found: [FileFinding]
        do {
            guard key != nil else { throw CocoaError(.fileReadUnknown) }
            comparingParts()
            found = try readParts(layout.root, layout.urls)
        } catch {
            report.notListened.append((holder, ListenText.partsAway))
            return
        }
        report.hasOtherFaults = !found.isEmpty
        // One that was first before and is not now no longer speaks for the book.
        let others = audio.dropFirst().filter { $0.checked?.partsKey != nil }.compactMap(\.id)
        try store.changeChecked(ofFiles: [holder] + others) { id, checked in
            if id == holder { checked?.setParts(found, key: key) } else { checked?.setParts([], key: nil) }
        }
    }
}

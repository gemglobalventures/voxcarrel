import Foundation
import os
import VoxCarrelCore

// Finding and mending damaged audio: the words of it, what the inspector offers for each
// thing found, and the mends. Nothing that is said here is inline in a view.

public enum MendText {
    static let listenTitle = "Listen Through for Damage"
    public static let lockedListen =
        "Listening through a book for damage is part of VoxCarrel Pro. The free bookmend command can do it too: bookmend listen <file>."

    /// Asked before the files of a book that differ in format are re-encoded.
    public static let reencodeQuestion = reencodeTitle + " " + reencodeLoss
    static let reencodeTitle = "Re-encode the parts that differ?"
    static let reencodeFileTitle = "Re-encode this file?"
    static let reencodeLoss = "This loses a little quality and cannot be undone. "
        + "The files as they are now go to the Trash, or stay beside the new ones where the drive has none, "
        + "so you can put one back if you prefer its sound."
    static let reencodeWait = "It can take a while, and cannot be stopped once it has begun. "
        + "Undo may no longer take back earlier changes after it."
    static let reencodeNotNow = "Nothing was re-encoded, as an import was begun meanwhile. "
        + "Finish or cancel the import, and then click Re-encode again."
    public static let reencodeButton = "Re-encode"
    public static let reencodeCancel = "Cancel"

    // MARK: In the inspector

    static let fillWithSilence = "Fill with Silence"
    static let moveIndex = "Move Index to Front"
    static let setLength = "Set Length"
    static let useOneList = "Use One Chapter List…"
    static let tidyChapters = "Tidy Chapters…"
    static let reencode = "Re-encode…"
    static let putInOrder = "Put Parts in Order…"
    public static let mendAll = "Mend All"
    public static let mendAllHelp =
        "Mends everything found in this book's files but for a re-encode and the order of its parts. Undo puts the files back exactly."

    /// What a button does, for its help tag.
    static func help(_ action: MendAction) -> String {
        switch action {
        case .mend: "Mends the file. Undo puts it back exactly."
        case .chapters: "Shows the chapters that would be written. Nothing is changed until you say so."
        case .reencode: "Makes the sound of this book all one format. You are asked first."
        case .partsOrder: "Shows the order the parts would be put in. Nothing is changed until you say so."
        }
    }

    public static let locked = "Mending this is part of VoxCarrel Pro. The free bookmend command can do it too."
    public static let aboutTitle = "About bookmend"
    static let aboutPage = URL(string: "https://gvdb.dev/apps/bookmend/")!

    static let away = "This file could not be read now, so it is not known what can be mended in it. Its drive may not be connected."
    static let noLongerFound = "This was not found when the file was looked at again. Check Files brings it up to date."

    /// Why something found has no button: a reason of the library's, which is a whole
    /// sentence or the end of one.
    static func refused(_ why: String) -> String {
        why.hasSuffix(".") ? why : "This cannot be mended here: \(why)."
    }

    static func partlyRefused(_ why: String) -> String {
        why.hasSuffix(".") ? why : "Part of this would be left as it is: \(why)."
    }

    static let nothingToReencode = "Nothing in this book can be re-encoded."

    /// A part that would be left out of a re-encode.
    static func leftOut(_ name: String?, _ why: String) -> String {
        (name.map { "\"\($0)\"" } ?? "A file") + " would be left as it is: " + (why.hasSuffix(".") ? String(why.dropLast()) : why) + "."
    }

    static let mp3NotReencoded = "MP3 books are not re-encoded"

    // MARK: While it works, and in the sheets

    static let readingChapters = "Reading the chapters…"
    static let comparingFormats = "Comparing the files of this book… This can take a while."
    static let readingOrder = "Reading the track numbers…"
    static let reencoding = "Re-encoding… This can take a while."
    static let orderingParts = "Putting the parts in order…"

    /// "Listening through it again before mending… 34%", "Mending 3 files: 34%…"
    /// - Parameter listens: How many of the files are listened to first.
    static func mendingLabel(_ done: Double, files: Int, listens: Int) -> String {
        let percent = "\(Int(done * 100))%"
        guard files > 1 else {
            return listens > 0 && done < 1 ? "Listening through it again before mending… \(percent)" : "Mending 1 file… This can take a while."
        }
        return "Mending \(files) files" + (listens > 0 ? ", listening through \(listens) again first" : "") + ": \(percent)…"
    }

    static let chaptersHeading = "Write These Chapters?"
    /// The note over the chapters when a list is left in the only file there is.
    static let chaptersNoteOneLeft = "One of the chapter lists in the file will hold these chapters. The other cannot be written "
        + "and stays as it is, so some players can go on showing its chapters. The sound is not touched, and Undo puts the file back exactly."
    static func listLeft(_ name: String) -> String {
        "One of the chapter lists in \"\(name)\" cannot be written and stays as it is, so some players can go on showing its chapters."
    }
    static let chaptersNote = "Every chapter list in the file will hold these chapters. The sound is not touched, and Undo puts the file back exactly."
    static let writeChapters = "Write These Chapters"
    static let mendAllNote = "These chapters will be written, and everything else that can be mended safely is mended with them. Undo puts the files back exactly."
    static let chaptersChanged = "Its chapters are not what they were when the list was shown, so they were left as they are. Ask for the list again."
    public static let cancel = "Cancel"

    public static let orderHeading = "Put Parts in Order"
    public static let orderNote = "The files are named and numbered in this order. Undo takes it back."
    /// The bookmarks and marks the catalogue has go with their parts. A place is known to the
    /// player alone and stays at its time, so it is only spoken of as one there may be.
    static let marksMove = "This book's bookmarks and marks are moved with the parts. "
        + "A place a player keeps in it is not, and may then be at another spot."
    static let placesStay = "If a player keeps a place in this book, it is not moved with the parts and may then be at another spot."
    public static let orderButton = "Put in Order"
    static let byTracks = "By track number"
    static let byNames = "By file name"
    static let noTrackOrder = "There is no order by track number: a part has none, or two have the same."
    static let partMissing = "A part of this book seems to be missing. Putting the parts in order numbers them without a gap, "
        + "so the missing part will not be found again."
    static let againstDiscs = "The disc numbers in these files give another order, so a player that sorts by disc "
        + "will still play them differently."

    static func listenTitle(unlocked: Bool) -> String {
        unlocked ? listenTitle : listenTitle + " (Pro)"
    }

    /// "Listening for damage: 34%…", and with several books "Listening for damage: book 2 of 5, 34%…"
    static func listening(_ done: Double, book: Int, of books: Int) -> String {
        let percent = "\(Int(done * 100))%"
        return "Listening for damage: " + (books > 1 ? "book \(book + 1) of \(books), " : "") + percent + "…"
    }

    /// What is said when the listen ends, of every book it was asked for.
    static func listened(_ reports: [ListenReport], stopped: Bool) -> String {
        func count(_ number: Int) -> String { number == 1 ? "1 file" : "\(number) files" }
        let files = reports.reduce(0) { $0 + $1.files }
        let damaged = reports.reduce(0) { $0 + $1.damaged.count }
        let reasons = reports.flatMap(\.notListened).map(\.reason)
        var parts: [String] = []
        if stopped || reports.contains(where: \.stopped) {
            parts.append("Stopped. \(count(files)) listened to so far; the rest will be listened to next time.")
        } else if files > 0 {
            parts.append("\(count(files)) listened to.")
        } else if reasons.isEmpty {
            parts.append("Nothing has changed since it was last listened to.")
        }
        if damaged > 0 {
            parts.append("Damaged sound was found in \(count(damaged)). The book's details say where.")
        } else if files > 0 {
            parts.append("No damaged sound was found.")
        }
        if !reasons.isEmpty { parts.append("\(count(reasons.count)) could not be listened to.") }
        // Each reason once.
        var said: Set<String> = []
        parts += reasons.filter { said.insert($0).inserted }
        return parts.joined(separator: " ")
    }
}

// MARK: What is offered

/// What a mend button begins.
public enum MendAction: Equatable, Sendable {
    /// The mend itself.
    case mend
    /// The chapters that would be written, to say yes to.
    case chapters
    /// The question before a re-encode.
    case reencode
    /// The choice of an order for the parts.
    case partsOrder
}

/// The button for one thing found in a file.
public struct MendButton: Equatable, Identifiable, Sendable {
    /// What it mends.
    public var fault: FileFault
    public var title: String
    /// How the file is mended; nil for what is done to the book as a whole.
    public var kinds: Set<AudioMendKind>?
    public var action: MendAction

    public var id: String { fault.rawValue }
    public var help: String { MendText.help(action) }

    /// Nil for a fault that the app cannot mend.
    init?(_ fault: FileFault) {
        self.fault = fault
        (title, kinds, action) = switch fault {
        case .soundDamaged: (MendText.fillWithSilence, [.silence], .mend)
        case .indexAtEnd: (MendText.moveIndex, [.index], .mend)
        case .wrongLength: (MendText.setLength, [.length], .mend)
        case .chaptersDisagree: (MendText.useOneList, [.chapters], .chapters)
        case .chaptersBroken: (MendText.tidyChapters, [.chapters], .chapters)
        case .mixedFormats: (MendText.reencode, nil, .reencode)
        case .partsOrder: (MendText.putInOrder, nil, .partsOrder)
        default: ("", nil, .mend)
        }
        if title.isEmpty { return nil }
    }
}

/// What can be mended in one file, as it was worked out for the inspector.
public struct FileMends: Equatable, Sendable {
    public var buttons: [MendButton] = []
    /// Said under what was found: why it has no button, or what would be left.
    public var notes: [FileFault: String] = [:]
    /// Said when the file could not be read now; nil when it could.
    public var away: String?

    public init() {}
}

/// One thing found in a file, as the inspector shows it.
public struct FindingLine: Equatable, Identifiable, Sendable {
    public var id: Int
    public var fault: FileFault
    public var text: String
    public var button: MendButton?
    public var note: String?
}

/// Said once, under the files of a book that has something to mend and no buttons.
public enum MendNote: Equatable, Sendable {
    case locked, keptOutside

    public var text: String {
        switch self {
        case .locked: MendText.locked
        case .keptOutside: MendReason.keptOutside
        }
    }
}

extension FileRow {
    /// The buttons for what was found in the file; none until they have been worked out.
    public var mendButtons: [MendButton] { mends.buttons }

    /// What was found in the file that the app can mend, each once.
    var faultsToMend: [FileFault] {
        guard !isMissing, file.role == .audio else { return [] }
        var seen: Set<FileFault> = []
        return (file.checked?.allFindings ?? []).map(\.fault).filter { MendButton($0) != nil && seen.insert($0).inserted }
    }

    /// What was found, each with its button or why it has none. A fault found twice has them
    /// under the last.
    public var findingLines: [FindingLine] {
        let findings = file.checked?.allFindings ?? []
        return findings.enumerated().map { index, finding in
            let isLast = !findings.dropFirst(index + 1).contains { $0.fault == finding.fault }
            return FindingLine(
                id: index, fault: finding.fault, text: FileCheckText.sentence(finding, chapters: chapters),
                button: isLast ? mends.buttons.first { $0.fault == finding.fault } : nil,
                note: isLast ? mends.notes[finding.fault] : nil)
        }
    }
}

extension BookDetail {
    /// Re-encoding is asked of the book as a whole, and never where every file is an MP3: that
    /// would read them through to no purpose.
    var isAllMP3: Bool { files.allSatisfy { $0.file.role != .audio || $0.file.format == .mp3 } }

    /// Each file with a mend that is safe to make without a question, and how.
    var safeMends: [(file: FileRow, kinds: Set<AudioMendKind>)] {
        files.compactMap { file in
            let kinds = file.mendButtons.reduce(into: Set<AudioMendKind>()) { $0.formUnion($1.kinds ?? []) }
            return kinds.isEmpty ? nil : (file, kinds)
        }
    }

    public var showsMendAll: Bool { safeMends.reduce(0) { $0 + $1.kinds.count } >= 2 }

    /// With the dots of a button that asks first, where it will show chapters.
    public var mendAllTitle: String {
        MendText.mendAll + (safeMends.contains { $0.kinds.contains(.chapters) } ? "…" : "")
    }

    /// Why the book has no buttons although something in it can be mended; nil when it has them.
    public func mendNote(unlocked: Bool) -> MendNote? {
        let canBeMended = files.contains { file in
            file.faultsToMend.contains { fault in
                switch fault {
                case .soundDamaged: file.file.checked?.listen?.silenceRefused == nil
                case .mixedFormats: !isAllMP3
                default: true
                }
            }
        }
        guard canBeMended else { return nil }
        return row.book.keptOutside ? .keptOutside : unlocked ? nil : .locked
    }
}

// MARK: The sheets

/// The chapters that would be written into the files of a book.
public struct MendChapters: Equatable, Sendable {
    public struct File: Equatable, Identifiable, Sendable {
        public var id: Int64
        public var name: String
        public var lines: [ChapterLine]
        /// One of the file's lists cannot be written, and stays as it is.
        var leavesAList = false
    }

    public var files: [File]
    /// Every mend that a yes is to; those of chapters hold the list that is shown.
    var wanted: [MendWanted]
    var isAll: Bool

    public var heading: String { isAll ? MendText.mendAll : MendText.chaptersHeading }
    public var note: String {
        guard isAll else { return files.contains(where: \.leavesAList) ? MendText.chaptersNoteOneLeft : MendText.chaptersNote }
        return ([MendText.mendAllNote] + files.filter(\.leavesAList).map { MendText.listLeft($0.name) }).joined(separator: " ")
    }
    public var writeTitle: String { isAll ? MendText.mendAll : MendText.writeChapters }
}

/// An order a book's parts can be put in.
public enum PartsChoice: Equatable, Hashable, Sendable {
    case tracks, names

    public var title: String { self == .tracks ? MendText.byTracks : MendText.byNames }
}

/// The choice of an order for the parts of a book.
public struct PartsToOrder: Equatable, Sendable {
    var bookId: Int64
    /// The names of the files in each order; nil where the track numbers give none.
    var byTracks: [String]?
    var byNames: [String]
    var namesGoAgainstDiscs: Bool
    /// The same, as the library is told of them when one is chosen.
    var shown: PartsOrderShown
    var partIsMissing = false
    /// Whether the book has bookmarks or marks kept by their time in its own sound.
    var hasMarksByTime = false
    public internal(set) var order: PartsChoice

    /// The orders there are, the one to begin with first.
    public var orders: [PartsChoice] { byTracks == nil ? [.names] : [.tracks, .names] }
    /// The files in the chosen order.
    public var names: [String] { order == .tracks ? byTracks ?? [] : byNames }
    public var noTracksNote: String? { byTracks == nil ? MendText.noTrackOrder : nil }
    /// What is said of marks, which go with the parts, and of places, which do not.
    public var placesNote: String { hasMarksByTime ? MendText.marksMove : MendText.placesStay }
    /// What is to be known before it is done.
    public var warnings: [String] {
        (partIsMissing ? [MendText.partMissing] : [])
            + (order == .names && namesGoAgainstDiscs ? [MendText.againstDiscs] : [])
    }
}

// MARK: What the worker is asked, and answers

/// What re-encoding a book would do, as it is told before the question is asked.
struct ReencodeOffer: Equatable, Sendable {
    /// Whether there is a file to re-encode.
    var canBegin: Bool
    /// What would be left as it is, or why nothing can be done; nil when all would be done.
    var note: String?

    /// - Parameter refused: The files that differ and would be left, each by its name, with why.
    init(files: Int, refused: [(name: String?, reason: String)]) {
        canBegin = files > 0
        // A long list is cut short: the message has to fit on the screen.
        let lines = refused.prefix(4).map { MendText.leftOut($0.name, $0.reason) }
        let more = refused.count - lines.count
        let left = lines.isEmpty ? nil : lines.joined(separator: " ") + (more > 0 ? " So would \(more) more." : "")
        note = canBegin ? left : left.map { MendText.nothingToReencode + " " + $0 } ?? MendText.noLongerFound
    }
}

/// A file to mend, and how. A save gives a book's files new rows, so the file is looked up
/// again by its row, or else by its place.
struct MendWanted: Equatable, Sendable {
    var bookId: Int64
    var fileId: Int64
    var path: String
    var kinds: Set<AudioMendKind>
    /// The chapters that were shown, for a mend of them that was asked about.
    var chapters: [Chapter]?

    init(bookId: Int64, file: FileRow, kinds: Set<AudioMendKind>, chapters: [Chapter]? = nil) {
        self.bookId = bookId
        fileId = file.id
        path = file.file.path
        self.kinds = kinds
        self.chapters = chapters
    }
}

/// What a mend came to, its files by their names.
struct MendDone: Equatable, Sendable {
    /// How many files were changed.
    var mended = 0
    var refused: [ResultSummary.Line] = []
    var stopped = false
}

/// What a re-encode came to, its files by their names.
struct ReencodeDone: Equatable, Sendable {
    var reencoded = 0
    /// How many files that differ were not re-encoded.
    var left = 0
    /// How many of the files as they were are in the Trash.
    var trashed = 0
    var refused: [ResultSummary.Line] = []
    var keptAt: [URL] = []
}

extension ReencodeDone {
    /// - Parameter names: The names of the book's files, by their rows as they are now.
    init(_ report: ReencodeReport, names: [Int64: String]) {
        self.init(
            reencoded: report.reencoded.count,
            // One that was re-encoded and differs still is named too, and was not left.
            left: Set(report.refused.map(\.0)).subtracting(report.reencoded).count, trashed: report.trashed,
            refused: report.refused.map { UserMessage.leftLine(names[$0.0], $0.1) },
            keptAt: report.keptAt)
    }
}

// MARK: The mends

extension AppModel {
    /// Whether a mend can be begun now: nothing else is running, and files can be changed.
    public var canMend: Bool {
        mendsAudio && canChangeFiles && storedPrompt == nil && review == nil
    }

    /// Works out what can be mended in the inspected book, off the main thread, and shows it
    /// beside what was found. What comes when another book is shown is dropped.
    ///
    /// One file is asked about at a time, so that the library answers other questions in between.
    public func workOutMends() {
        mendsAreWorkedOut = mendsAudio
        guard mendsAudio, let worker, case .one(let detail, _) = inspecting, !detail.row.book.keptOutside,
              detail.files.contains(where: { !$0.faultsToMend.isEmpty })
        else { return }
        let generation = inspectorGeneration, bookId = detail.row.id
        spawn {
            var found: [Int64: FileMends] = [:]
            for file in detail.files where !file.faultsToMend.isEmpty {
                found[file.id] = await worker.mends(of: file, isAllMP3: detail.isAllMP3)
                guard generation == self.inspectorGeneration else { return }
            }
            await self.beforeUsingMends?(bookId)
            self.show(found, inBook: bookId, generation)
        }
    }

    /// Takes note of a licence that was put in or taken out while a book is shown: its buttons
    /// come, or go. Does nothing while the licence is as it was.
    public func noteLicence() {
        guard mendsAudio != mendsAreWorkedOut else { return }
        if mendsAudio { return workOutMends() }
        mendsAreWorkedOut = false
        guard case .one(var detail, let draft) = inspecting else { return }
        for index in detail.files.indices { detail.files[index].mends = FileMends() }
        inspecting = .one(detail, draft)
    }

    /// Not when the book is no longer the one shown, has been read again since, or the licence went.
    private func show(_ mends: [Int64: FileMends], inBook bookId: Int64, _ generation: Int) {
        guard mendsAudio, generation == inspectorGeneration, case .one(var detail, let draft) = inspecting,
              detail.row.id == bookId
        else { return }
        for index in detail.files.indices {
            if let known = mends[detail.files[index].id] { detail.files[index].mends = known }
        }
        inspecting = .one(detail, draft)
    }

    /// The inspected book, when its files may be mended now.
    private var bookToMend: BookDetail? {
        // SV7, FL12
        guard canMend, case .one(let detail, _) = inspecting,
              !holdsMissing([detail.row.id]), !detail.row.book.keptOutside
        else { return nil }
        return detail
    }

    /// A mend button of the inspector.
    public func press(_ button: MendButton, ofFile fileId: Int64) async {
        switch button.action {
        case .mend: await mend(fileId: fileId, kinds: button.kinds ?? [])
        case .chapters:
            guard let detail = bookToMend, let file = detail.files.first(where: { $0.id == fileId }) else { return }
            await showChapters([MendWanted(bookId: detail.row.id, file: file, kinds: [.chapters])], isAll: false)
        case .reencode: await askToReencode()
        case .partsOrder: await showPartsOrder()
        }
    }

    /// Mends one file of the inspected book.
    public func mend(fileId: Int64, kinds: Set<AudioMendKind>) async {
        guard let detail = bookToMend, let file = detail.files.first(where: { $0.id == fileId }), !kinds.isEmpty else { return }
        await mend([MendWanted(bookId: detail.row.id, file: file, kinds: kinds)])
    }

    /// Makes every mend the inspected book has a button for but a re-encode and the order of
    /// its parts, as one operation. Where chapters are among them, they are shown first.
    public func mendAll() async {
        guard let detail = bookToMend else { return }
        let wanted = detail.safeMends.map { MendWanted(bookId: detail.row.id, file: $0.file, kinds: $0.kinds) }
        guard !wanted.isEmpty else { return }
        if wanted.contains(where: { $0.kinds.contains(.chapters) }) {
            await showChapters(wanted, isAll: true)
        } else {
            await mend(wanted)
        }
    }

    private func mend(_ wanted: [MendWanted]) async {
        let stop = OSAllocatedUnfairLock(initialState: false)
        await perform(MendText.mendingLabel(wanted.count > 1 ? 0 : 1, files: wanted.count, listens: 0)) { worker in
            guard await worker.booksAreReachable() else { throw LibraryError.booksNotReachable }
            let listens = try await worker.listensBeforeMending(wanted)
            // One file that is only written is done before anybody could stop it.
            if listens > 0 || wanted.count > 1 {
                fileCheckStop = stop
                isCheckingFiles = true
                busyLabel = MendText.mendingLabel(0, files: wanted.count, listens: listens)
            }
            defer {
                isCheckingFiles = false
                fileCheckStop = nil
            }
            let summary = UserMessage.mendSummary(of: try await worker.mend(
                wanted,
                progress: { [weak self] done in
                    Task { @MainActor [weak self] in
                        guard let self, self.isCheckingFiles else { return }
                        self.busyLabel = MendText.mendingLabel(done, files: wanted.count, listens: listens)
                    }
                },
                isCancelled: { stop.withLock { $0 } }))
            if !summary.isClean { result = summary }
        }
    }

    // MARK: Chapters

    /// Reads the chapters that would be written, and shows them.
    private func showChapters(_ wanted: [MendWanted], isAll: Bool) async {
        guard let worker = await begin(MendText.readingChapters) else { return }
        do {
            guard await worker.booksAreReachable() else { throw LibraryError.booksNotReachable }
            let sheet = try await worker.chaptersToWrite(wanted, isAll: isAll)
            if sheet.files.isEmpty { alert = MendText.noLongerFound } else if inspects(wanted[0].bookId) { mendChapters = sheet }
        } catch {
            show(error)
        }
        // Nothing in the library was changed, so there is nothing to read again.
        busyLabel = nil
    }

    /// Writes the chapters that are shown.
    public func writeChapters() async {
        guard let sheet = mendChapters, mendsAudio, filesCanChange, busyLabel == nil else { return }
        mendChapters = nil
        await mend(sheet.wanted)
    }

    public func cancelChapters() { mendChapters = nil }

    /// Whether the book is still the one the inspector shows.
    private func inspects(_ bookId: Int64) -> Bool {
        if case .one(let detail, _) = inspecting { detail.row.id == bookId } else { false }
    }

    // MARK: Re-encoding

    /// Compares the inspected book's files, and asks whether to re-encode those that differ
    /// (`PendingPrompt.reencode`). Where none can be re-encoded, says why, and asks nothing.
    public func askToReencode() async {
        guard let detail = bookToMend, let worker = await begin(MendText.comparingFormats) else { return }
        let id = detail.row.id
        var offer: ReencodeOffer?
        do {
            guard await worker.booksAreReachable() else { throw LibraryError.booksNotReachable }
            offer = try await worker.reencodeOffer(ofBook: id)
        } catch {
            show(error)
        }
        // Nothing in the library was changed, so there is nothing to read again.
        busyLabel = nil
        guard let offer, inspects(id) else { return }
        guard offer.canBegin else {
            alert = offer.note
            return
        }
        let isOneFile = detail.files.filter { $0.file.role == .audio }.count == 1
        _ = raise(.reencode(bookId: id, isOneFile: isOneFile, left: offer.note))
    }

    /// Goes on with the re-encode that was asked about.
    public func confirmReencode() async {
        guard busyLabel == nil, case .reencode(let bookId, _, _) = storedPrompt else { return }
        storedPrompt = nil
        guard review == nil else {
            alert = MendText.reencodeNotNow
            return
        }
        guard inspects(bookId) else { return }
        await reencodeMixed()
    }

    /// Re-encodes the files of the inspected book that differ in format. It cannot be stopped,
    /// nor undone.
    public func reencodeMixed() async {
        guard let detail = bookToMend else { return }
        let id = detail.row.id
        await perform(MendText.reencoding) { worker in
            guard await worker.booksAreReachable() else { throw LibraryError.booksNotReachable }
            let done = try await worker.reencode(bookId: id)
            let summary = UserMessage.reencodeSummary(of: done)
            if summary.isClean { alert = UserMessage.reencoded(done) } else { result = summary }
        }
    }

    // MARK: The parts in order

    /// Reads the orders the inspected book's parts can be put in, and shows them.
    private func showPartsOrder() async {
        guard let detail = bookToMend, let worker = await begin(MendText.readingOrder) else { return }
        do {
            guard await worker.booksAreReachable() else { throw LibraryError.booksNotReachable }
            var sheet = try await worker.partsToOrder(bookId: detail.row.id)
            sheet.partIsMissing = detail.files.contains { $0.file.checked?.allFindings.contains { $0.fault == .partMissing } ?? false }
            if inspects(detail.row.id) { partsToOrder = sheet }
        } catch {
            show(error)
        }
        busyLabel = nil
    }

    public func choosePartsOrder(_ order: PartsChoice) {
        guard partsToOrder?.orders.contains(order) == true else { return }
        partsToOrder?.order = order
    }

    public func cancelPartsOrder() { partsToOrder = nil }

    /// Puts the inspected book's parts in this order. Closes the sheet it was chosen in.
    public func putPartsInOrder(order: PartsChoice) async {
        guard let detail = bookToMend else { return }
        let id = partsToOrder?.bookId ?? detail.row.id, shown = partsToOrder?.shown
        partsToOrder = nil
        let titles = [id: rows.first { $0.id == id }?.book.title ?? detail.row.book.title]
        await perform(MendText.orderingParts) { worker in
            let summary = UserMessage.summary(of: try await worker.putPartsInOrder(bookId: id, order: order, shown: shown), titles: titles)
            if !summary.isClean { result = summary }
        }
    }

    /// The page about the free command that mends too.
    public func openAboutBookmend() { opener.openWeb(MendText.aboutPage) }
}

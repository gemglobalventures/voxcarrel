import Foundation
import VoxCarrelCore

/// What is said of a highlight's place and day.
enum HighlightText {
    private static let american = Locale(identifier: "en_US")

    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(american))
    }

    /// "12 highlights", "1 highlight", "No highlights".
    static func count(_ count: Int) -> String {
        switch count {
        case ..<1: "No highlights"
        case 1: "1 highlight"
        default: "\(number(count)) highlights"
        }
    }

    /// "3 marks", "1 mark".
    static func marks(_ count: Int) -> String {
        count == 1 ? "1 mark" : "\(number(count)) marks"
    }

    /// Farther than any book goes, in seconds, pages or locations: a place beyond it, as
    /// only a faulty source gives, is not named.
    private static let farthest = 1e9

    /// "Location 1,204", "Page 87", "at 16 h 54 min", and for a clip with an end
    /// "at 16 h 54 min, 30 seconds long". Nil when there is no place to name: none
    /// given, or only the highlight's turn in its source's own order.
    static func place(location: Double?, end: Double?, kind: HighlightLocationKind?) -> String? {
        guard let location, (0...farthest).contains(location), let kind else { return nil }
        switch kind {
        case .location: return "Location \(number(Int(location.rounded())))"
        case .page: return "Page \(number(Int(location.rounded())))"
        case .order: return nil
        case .time:
            let at = "at \(time(location))"
            guard let end, (0...farthest).contains(end), let long = length(end - location) else { return at }
            return "\(at), \(long) long"
        }
    }

    /// A time into an audiobook, to the minute: "16 h 54 min", "54 min"; in the first
    /// minute, "42 sec". Never later than it is.
    static func time(_ seconds: Double) -> String {
        let whole = Int(seconds)
        let (hours, minutes) = (whole / 3600, whole % 3600 / 60)
        if hours > 0 { return "\(hours) h \(minutes) min" }
        return minutes > 0 ? "\(minutes) min" : "\(whole) sec"
    }

    /// How long a clip is: "30 seconds", "1 second", "2 min 30 sec", "2 min". Nil for
    /// one of no length.
    static func length(_ seconds: Double) -> String? {
        let whole = Int(seconds.rounded())
        guard whole > 0 else { return nil }
        if whole < 60 { return whole == 1 ? "1 second" : "\(whole) seconds" }
        return whole % 60 == 0 ? "\(whole / 60) min" : "\(whole / 60) min \(whole % 60) sec"
    }

    /// The day, as the locale writes a date of middling length: "4 May 2016".
    static func date(_ date: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    static let emptyMark = "Marked while listening"
}

/// One highlight as the inspector and the sheet show it.
public struct HighlightRow: Identifiable, Equatable, Sendable {
    public var id: Int64
    /// The passage; empty for a note alone, and for a bare mark.
    public var text: String
    public var note: String?
    /// Where in the book it is; nil when that is not known.
    public var placeText: String?
    /// The day it was made; nil when that is not known.
    public var dateText: String?
    /// "Readwise", "Audible", "Added here".
    public var sourceText: String
    /// The highlight's own page at its source, when it has one that is safe to open.
    public var link: URL?
    /// Whether the owner added it here.
    public var isOwn: Bool
    /// True for a mark with no words and no note: a place in an audiobook, and no more.
    public var isEmptyMark: Bool
    var source: HighlightSource

    public init(_ highlight: Highlight, calendar: Calendar = .current, locale: Locale = .current) {
        id = highlight.id ?? 0
        text = highlight.text.trimmed
        note = highlight.note?.trimmedOrNil
        placeText = HighlightText.place(
            location: highlight.location, end: highlight.endLocation, kind: highlight.locationKind)
        dateText = highlight.madeAt.map { HighlightText.date($0, calendar: calendar, locale: locale) }
        source = highlight.source
        sourceText = highlight.source.title
        link = highlight.link.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil }
        isOwn = highlight.source == .own
        isEmptyMark = text.isEmpty && note == nil
    }

    /// Another person's mark, said as a highlight is.
    public init(_ mark: PatronMark, calendar: Calendar = .current, locale: Locale = .current) {
        id = mark.id ?? 0
        text = mark.text.trimmed
        note = mark.note?.trimmedOrNil
        placeText = HighlightText.place(location: mark.location, end: mark.endLocation, kind: mark.locationKind)
        dateText = mark.madeAt.map { HighlightText.date($0, calendar: calendar, locale: locale) }
        source = mark.source
        sourceText = mark.source.title
        link = nil
        isOwn = false
        isEmptyMark = text.isEmpty && note == nil
    }

    /// Where and when, on one line: "Location 1,204 · 4 May 2016". Nil when neither is known.
    public var captionText: String? {
        let parts = [placeText, dateText].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The same with where it came from, which is always known: "Page 87 · Readwise".
    public var sourcedCaptionText: String {
        [placeText, dateText, sourceText].compactMap { $0 }.joined(separator: " · ")
    }

    /// What the command that opens the highlight at its source says: "Open in
    /// Readwise". Nil when it has no page there to open.
    public var openTitle: String? {
        link == nil ? nil : "Open in \(sourceText)"
    }

    /// What stands in for the words of a bare mark; nil for any other highlight.
    public var markText: String? {
        isEmptyMark ? HighlightText.emptyMark : nil
    }

    /// What Copy puts on the clipboard: the passage, and the note on a line after it
    /// when there is one. Nil when there are no words at all.
    var copyText: String? {
        let parts = [text.trimmedOrNil, note].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// Whether the passage or the note holds every one of these words, whatever their case.
    func holds(_ words: [String]) -> Bool {
        let said = text + "\n" + (note ?? "")
        return words.allSatisfy { said.localizedCaseInsensitiveContains($0) }
    }
}

/// One other person's marks of a book, shown under the book's own highlights and not changed here.
public struct OthersMarks: Equatable, Identifiable, Sendable {
    /// The person's id.
    public var id: Int64
    public var name: String
    public var rows: [HighlightRow]

    /// "Maya's marks".
    public var title: String { "\(name)'s marks" }
}

/// What the inspector says of the one inspected book's highlights.
public struct HighlightsSummary: Equatable, Sendable {
    /// "12 highlights", "1 highlight", "No highlights".
    public var countText: String
    /// The first three, in the order of the book.
    public var first: [HighlightRow]
    /// Whether the book has more than those.
    public var hasMore: Bool
    /// One line for each other person with marks of the book, by name: "Maya: 3 marks".
    public var others: [String] = []

    static let shown = 3

    public init(count: Int, highlights: [Highlight]) {
        countText = HighlightText.count(count)
        first = highlights.prefix(Self.shown).map { HighlightRow($0) }
        hasMore = count > first.count
    }

    /// Whether there is anything for the sheet to show: the book's own highlights, or
    /// someone else's marks.
    public var canShowAll: Bool { hasMore || !first.isEmpty || !others.isEmpty }
}

extension BookRow {
    /// For the list's Highlights column: how many, and nothing for none.
    public var highlightCountText: String {
        highlightCount > 0 ? HighlightText.number(highlightCount) : ""
    }
}

// Highlights on the books of the library: counted on the rows, shown in the inspector,
// and listed, added to and tidied in a sheet. A highlight is kept in the catalogue only:
// no file is opened or written, and none of this is something Undo reverses.

extension AppModel {
    // MARK: Counts

    /// How many highlights a book has, as last read with the rows.
    public func highlightCount(for bookId: Int64) -> Int {
        highlightCounts[bookId] ?? 0
    }

    /// How many books have a highlight.
    public var highlightedBookCount: Int {
        sidebar.highlightedCount
    }

    // MARK: The inspector

    /// The highlights of the one inspected book; nil when one book of the library is
    /// not what is inspected.
    public var inspectedHighlights: HighlightsSummary? {
        guard case .one(let detail, _) = inspecting else { return nil }
        // Until the book's own have been read, how many is known from its row.
        let count = detail.highlights.isEmpty ? highlightCount(for: detail.row.id) : detail.highlights.count
        var summary = HighlightsSummary(count: count, highlights: detail.highlights)
        // As in the sheet, someone with no name here is left out.
        summary.others = detail.othersMarkCounts
            .compactMap { id, count in patronNames[id].map { (name: $0, count: count) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { "\($0.name): \(HighlightText.marks($0.count))" }
        return summary
    }

    /// Whether the inspected book's highlights can be shown now: one book of the
    /// library is inspected, nothing is running, no question is waiting, and no sheet
    /// of the window is up. One sheet at a time.
    public var canShowHighlights: Bool {
        guard case .one = inspecting else { return false }
        return isLibraryOpen && busyLabel == nil && storedPrompt == nil && windowSheet(progressDue: false) == nil
    }

    /// Whether a highlight can be added now: to the one inspected book of the library.
    public var canAddHighlight: Bool {
        canShowHighlights
    }

    /// Opens the sheet of the inspected book's highlights; with `adding`, at its form
    /// for a new one.
    public func beginHighlights(adding: Bool = false) {
        guard canShowHighlights, case .one(let detail, _) = inspecting, let worker else { return }
        let session = HighlightsSession(
            model: self, worker: worker, book: detail.row.book,
            title: detail.row.book.title.trimmedOrNil ?? "Untitled book", highlights: detail.highlights)
        if adding { session.beginAdd() }
        highlights = session
        session.read()
    }

    public func closeHighlights() {
        highlights = nil
    }
}

/// The state of the sheet of one book's highlights. It decides everything the sheet shows.
@MainActor @Observable
public final class HighlightsSession {
    @ObservationIgnored private unowned let model: AppModel
    @ObservationIgnored private let worker: LibraryWorker
    @ObservationIgnored let bookId: Int64
    /// The reading of the book's highlights that is running, or the last that ran.
    /// Tests wait for it.
    @ObservationIgnored var reading: Task<Void, Never>?

    /// The book as it was when the sheet opened: what the exported note says of it.
    @ObservationIgnored private let book: Book

    init(model: AppModel, worker: LibraryWorker, book: Book, title: String, highlights: [Highlight]) {
        self.model = model
        self.worker = worker
        self.book = book
        bookId = book.id ?? 0
        self.title = title
        all = highlights.map { HighlightRow($0) }
    }

    /// The book's title.
    public let title: String
    /// Every highlight of the book, in the order of the book.
    private var all: [HighlightRow]
    /// Narrows `rows` and `others` to the highlights and marks whose passage or note holds its words.
    public var filterText = ""

    /// Each other person's marks of the book, under their name, whatever the filter.
    private var allOthers: [OthersMarks] = []

    private var filterWords: [String] {
        filterText.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// The highlights shown: all of them, or those the filter leaves.
    public var rows: [HighlightRow] {
        let words = filterWords
        return words.isEmpty ? all : all.filter { $0.holds(words) }
    }

    /// Each other person's marks of the book that the filter leaves, under their name: shown
    /// only, never changed, removed or exported here. A person none of whose marks is left is not.
    public var others: [OthersMarks] {
        let words = filterWords
        guard !words.isEmpty else { return allOthers }
        return allOthers.compactMap { part in
            var part = part
            part.rows = part.rows.filter { $0.holds(words) }
            return part.rows.isEmpty ? nil : part
        }
    }

    /// "12 highlights": all the book has, whatever the filter.
    public var countText: String {
        HighlightText.count(all.count)
    }

    /// What is said in place of the list when it is empty; nil when it is not.
    public var emptyText: String? {
        if all.isEmpty { return "This book has no highlights yet." }
        return rows.isEmpty ? "No highlights match." : nil
    }

    /// Reads the book's highlights as they are now.
    func read() {
        reading = Task { [weak self] in await self?.reload() }
    }

    private func reload() async {
        guard let read = try? await worker.highlights(forBook: bookId) else { return }
        all = read.map { HighlightRow($0) }
        let marks = (try? await worker.marksOfOthers(ofBook: bookId)) ?? []
        let names = model.patronNames
        var parts: [OthersMarks] = []
        for mark in marks {
            guard let name = names[mark.patronId] else { continue }
            if parts.last?.id == mark.patronId {
                parts[parts.count - 1].rows.append(HighlightRow(mark))
            } else {
                parts.append(OthersMarks(id: mark.patronId, name: name, rows: [HighlightRow(mark)]))
            }
        }
        allOthers = parts
    }

    /// One change to the book's highlights, as an operation of the model's: everything
    /// is read again when it ends. Returns whether it was made.
    private func change(_ label: String, _ work: (LibraryWorker) async throws -> Void) async -> Bool {
        guard model.highlights === self, model.busyLabel == nil else { return false }
        var done = false
        await model.perform(label) { worker in
            try await work(worker)
            done = true
        }
        await reload()
        return done
    }

    // MARK: Exporting

    public let exportTitle = HighlightsMarkdown.exportTitle

    /// Whether there is anything to export: the highlights shown, when there are any.
    public var canExport: Bool { !rows.isEmpty }

    /// The highlights shown, as one Markdown note; nil when there are none.
    public var markdown: String? {
        canExport ? HighlightsMarkdown.note(for: book, highlights: rows) : nil
    }

    // MARK: Bear

    public let bearTitle = BearNote.sendTitle

    /// The address that makes these highlights a new note in Bear; nil when there are
    /// none, or they are too long to hand over that way.
    public var bearURL: URL? {
        guard canExport else { return nil }
        return BearNote.url(text: HighlightsMarkdown.note(for: book, highlights: rows, dated: false, properties: false))
    }

    /// Hands the highlights to Bear as a new note. When they are too long for that,
    /// nothing is sent and `problem` says what to do instead. Returns whether they were handed over.
    @discardableResult
    public func sendToBear() -> Bool {
        guard canExport else { return false }
        guard let url = bearURL else {
            bearProblem = BearNote.tooLong
            return false
        }
        bearProblem = nil
        model.opener.openWeb(url)
        return true
    }

    /// What is said when the highlights could not be handed to Bear; nil otherwise.
    public private(set) var bearProblem: String?

    /// What the note's file is called unless the owner says otherwise.
    public var exportFileName: String { HighlightsMarkdown.fileName(for: book) }

    /// Writes the note to `url`. Nothing of the library changes. Returns whether it was written.
    @discardableResult
    public func export(to url: URL) -> Bool {
        guard let markdown else { return false }
        do {
            try Data(markdown.utf8).write(to: url, options: .atomic)
            return true
        } catch {
            model.alert = "The note could not be saved. " + error.localizedDescription
            return false
        }
    }

    // MARK: Copying and opening

    public func canCopy(_ row: HighlightRow) -> Bool {
        row.copyText != nil
    }

    /// Puts the passage on the clipboard, and the note on a line after it when there is one.
    public func copy(_ row: HighlightRow) {
        guard let text = row.copyText else { return }
        model.writeClipboard(text)
    }

    /// Opens the highlight's own page at its source, when it has one.
    public func open(_ row: HighlightRow) {
        guard let link = row.link else { return }
        model.opener.openWeb(link)
    }

    // MARK: Adding

    /// Whether the form for a new highlight is shown.
    public private(set) var isAdding = false
    /// The passage of the new highlight.
    public var newText = ""
    /// The note of the new highlight.
    public var newNote = ""

    public func beginAdd() {
        isAdding = true
    }

    /// Puts the form away, with what was typed in it.
    public func cancelAdd() {
        isAdding = false
        newText = ""
        newNote = ""
    }

    /// A highlight needs a passage, a note, or both.
    public var canAdd: Bool {
        isAdding && (newText.trimmedOrNil != nil || newNote.trimmedOrNil != nil) && model.busyLabel == nil
    }

    public func add() async {
        guard canAdd else { return }
        let (text, note, bookId) = (newText, newNote, bookId)
        let added = await change("Adding highlight…") { worker in
            try await worker.addHighlight(text: text, note: note, toBook: bookId)
        }
        if added { cancelAdd() }
    }

    // MARK: The note

    /// The highlight whose note is being written; nil when none is.
    public private(set) var editing: HighlightRow?
    /// The note as it is being written.
    public var noteDraft = ""

    public func editNote(_ row: HighlightRow) {
        editing = row
        noteDraft = row.note ?? ""
    }

    public func cancelEditNote() {
        editing = nil
        noteDraft = ""
    }

    /// Keeps the note as written; a blank one takes the note away.
    public func saveNote() async {
        guard let row = editing else { return }
        let note = noteDraft
        let saved = await change("Saving note…") { worker in
            try await worker.setNote(note, onHighlight: row.id)
        }
        if saved { cancelEditNote() }
    }

    // MARK: Deleting

    /// The highlight the owner is being asked about deleting; nil when none is.
    public private(set) var deleting: HighlightRow?
    public let deleteTitle = "Delete this highlight?"

    /// What deleting will mean, under the question; nil while nothing is asked.
    public var deleteMessage: String? {
        guard let row = deleting else { return nil }
        return row.isOwn
            ? "It is one you added here, and cannot be brought back."
            : "It will come back the next time highlights are imported from \(row.source.title)."
    }

    /// Asks whether to delete the highlight. Nothing is done until `confirmDelete`.
    public func delete(_ row: HighlightRow) {
        deleting = row
    }

    public func cancelDelete() {
        deleting = nil
    }

    public func confirmDelete() async {
        guard let row = deleting else { return }
        deleting = nil
        _ = await change("Deleting highlight…") { worker in
            try await worker.deleteHighlight(id: row.id)
        }
    }

    // MARK: Closing

    public func close() {
        guard model.highlights === self else { return }
        model.closeHighlights()
    }
}

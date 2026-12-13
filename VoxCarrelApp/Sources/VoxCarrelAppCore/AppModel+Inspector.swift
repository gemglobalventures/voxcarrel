import Foundation
import VoxCarrelCore

// What the inspector asks of the model (plan Task 10). N1–N10.

/// N3: the cover the inspector shows for a draft.
public enum DraftCover: Equatable, Sendable {
    /// The book's own cover, as stored.
    case stored
    /// An image chosen and not yet saved.
    case chosen(Data)
    /// No cover: the book has none, or it is to be removed.
    case none
}

extension AppModel {
    /// N1: the fields of the one inspected book to mark "saved in app only"; empty when
    /// one book is not what is inspected.
    public var appOnlyMarkers: Set<MetadataField> {
        guard case .one(let detail, let draft) = inspecting else { return [] }
        // R7: a book with no files has no file that "cannot hold" a field.
        guard detail.row.hasFiles else { return [] }
        return draft.appOnlyMarkers(hasCover: detail.row.coverURL != nil)
    }

    /// The lines of the "Read" list for the one inspected book; empty when one book is not
    /// what is inspected.
    public var readingsOfSelected: [ReadingLine] {
        guard case .one(let detail, _) = inspecting else { return [] }
        return detail.readings.map { ReadingLine($0, names: patronNames) }
    }

    /// N3
    public var draftCover: DraftCover {
        guard case .one(let detail, let draft) = inspecting else { return .none }
        switch draft.cover {
        case .keep: return detail.row.coverURL == nil ? .none : .stored
        case .remove: return .none
        case .set(let image): return .chosen(image.data)
        }
    }

    /// N3: whether there is a cover for Remove Cover to take away.
    public var canRemoveCover: Bool {
        draftCover != .none
    }

    /// N11: the books that have edits not yet saved: the inspected book, or every book of
    /// the selection whose shared fields were changed. Empty when there is nothing to save.
    public var editedBookIds: Set<Int64> {
        switch inspecting {
        case .nothing, .missing: []
        case .one(let detail, let draft): draft.isDirty ? [detail.row.id] : []
        case .many(let draft): draft.isDirty ? Set(draft.books.compactMap(\.id)) : []
        }
    }

    static let editedText = "Edited · not saved"

    /// N11: what the inspector says at its top while there are edits not yet saved; nil
    /// when there are none.
    public var inspectorEditedText: String? {
        hasUnsavedChanges ? Self.editedText : nil
    }

    /// N11: what the mark beside an edited book's title says when the pointer rests on it.
    public var editedBadgeHelp: String { "Has unsaved changes" }

    /// N8: what a bulk field is given when its text is typed.
    public func setBulkText(_ text: String, for field: BulkField) {
        updateBulkDraft { $0.setText(text, for: field) }
    }
}

extension BookDetail {
    /// N2: why the book needs attention, each reason a line of its own; empty when
    /// there is nothing to say.
    public var attentionReasons: [String] {
        var reasons: [String] = []
        // R7: a book with no files is never filed, and has no file to miss.
        guard row.hasFiles else { return [] }
        if row.book.needsAttention {
            // What the library's folder layout needs, when that is known; otherwise the
            // standard layout's need of an author.
            let lacksAuthor = missingForFiling?.contains(.author) ?? row.firstAuthorText.isEmpty
            if lacksAuthor { reasons.append("Add an author to file this book") }
            let others = (missingForFiling ?? []).filter { $0 != .author }
            if !others.isEmpty { reasons.append(FolderPattern.unfiledReason(missing: others)) }
            // FL14: whatever else the library says stands in the way: the folder the
            // book belongs in is another book's. (What the layout needs is said above.)
            if !lacksAuthor, others.isEmpty, let unfiledReason { reasons.append(unfiledReason) }
        }
        let unfound = files.filter(\.isMissing)
        // A file left where it was, outside the library, may only be on a drive that
        // is not connected: it is not called missing, and the book can still be edited.
        if unfound.contains(where: { !$0.isKeptOutside }) {
            reasons.append("Some files are missing")
        } else if !unfound.isEmpty {
            reasons.append(Self.outOfReachReason)
        }
        return reasons
    }

    /// What is said of a book kept outside the library whose files cannot be found.
    public static let outOfReachReason =
        "Its files cannot be reached: the drive may not be connected. Changes you make are kept in the library"

    /// N4: whether any file's tags could not be written, so that writing them again is offered.
    public var showsRewriteTags: Bool {
        files.contains { $0.file.writeProblem != nil }
    }

    /// Whether any file's length header is wrong and can be repaired, so that repairing is offered.
    public var showsRepairLength: Bool {
        row.repairableLengthFiles > 0
    }

    /// N5: "7h 42m · 12 chapters" for a book with audio; nil when it has none, or
    /// neither is known.
    public var audioSummaryText: String? {
        guard row.hasAudio else { return nil }
        var parts: [String] = []
        if !row.lengthText.isEmpty { parts.append(row.lengthText) }
        if chapterCount > 0 { parts.append(chapterCount == 1 ? "1 chapter" : "\(chapterCount) chapters") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "93,600 words · about 312 pages" for a book whose ebook's words were counted;
    /// "212 pages" for one with pages only (a PDF's). Nil when neither is known. Pages
    /// worked out from the words are said to be about so many.
    public func extentText(locale: Locale = .current) -> String? {
        let book = row.book
        func number(_ value: Int) -> String { value.formatted(.number.locale(locale)) }
        func pages(_ count: Int) -> String { count == 1 ? "1 page" : "\(number(count)) pages" }
        var parts: [String] = []
        let words = book.wordCount ?? 0
        if words > 0 { parts.append(words == 1 ? "1 word" : "\(number(words)) words") }
        if let count = book.pageCount, count > 0 {
            let worked = words > 0 && count == WordCount.pages(forWords: words)
            parts.append(worked ? "about \(pages(count))" : pages(count))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension Book {
    /// N6: when the book was started and finished, each on a line of its own:
    /// "Started 3 Nov 2026". Dates the book's status does not go with are left out.
    public func readDateLines(locale: Locale = .current, timeZone: TimeZone = .current) -> [String] {
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone)
        var lines: [String] = []
        if readStatus != .unread, let dateStarted {
            lines.append("Started \(dateStarted.formatted(style))")
        }
        if readStatus == .finished, let dateFinished {
            lines.append("Finished \(dateFinished.formatted(style))")
        }
        return lines
    }
}

extension BookDraft {
    /// N7: a click on a star gives that rating; a click on the star that is the rating
    /// already takes the rating away.
    public mutating func clickStar(_ star: Int) {
        let star = min(max(star, 0), 5)
        rating = star == rating ? 0 : star
    }
}

extension FileRole {
    /// N10
    public var title: String {
        switch self {
        case .audio: "Audiobook"
        case .ebook: "Ebook"
        case .extra: "Extra"
        }
    }
}

extension BulkField {
    /// N9: the field's label in the inspector.
    public var title: String {
        switch self {
        case .authors: "Author"
        case .narrators: "Narrator"
        case .series: "Series"
        case .year: "Year"
        case .publisher: "Publisher"
        case .language: "Language"
        case .tags: "Add tags"
        }
    }

    /// N9: whether the field takes several values, separated by semicolons.
    public var takesSeveral: Bool {
        self == .authors || self == .narrators || self == .tags
    }
}

extension BulkDraft {
    /// N9: "5 books selected"
    public var headline: String {
        books.count == 1 ? "1 book selected" : "\(books.count) books selected"
    }

    /// N8: the text in a field's box: what was typed, or for a field not touched, the
    /// value every book has. Tags are added, so their box starts empty.
    public func text(for field: BulkField) -> String {
        if let typed = values[field] { return typed }
        if field != .tags, case .same(let text) = shared(field) { return text }
        return ""
    }

    /// N8: what an empty box says: "Mixed" for a field not touched whose books differ.
    public func placeholder(for field: BulkField) -> String {
        field != .tags && values[field] == nil && shared(field) == .mixed ? "Mixed" : ""
    }

    /// N8: takes the text of a field's box as the field's value.
    ///
    /// A box that says what it said before anything was typed leaves the field
    /// untouched: the value every book has, or for tags, nothing. So does an emptied box
    /// of a field whose books differ: it is back to "Mixed", and never means "clear this
    /// on every book". Emptying a box that showed a value every book has does clear the
    /// field on every book, and `note(for:)` says so.
    public mutating func setText(_ text: String, for field: BulkField) {
        if field == .tags {
            values[field] = text.isEmpty ? nil : text
            return
        }
        let isBlank = field.takesSeveral ? NameListText.names(from: text).isEmpty : text.trimmed.isEmpty
        switch shared(field) {
        case .same(let common):
            // Nothing to clear where no book has a value.
            values[field] = text == common || (isBlank && common.isEmpty) ? nil : text
        case .mixed:
            values[field] = isBlank ? nil : text
        }
    }

    /// N8: what to say under a field's box: that saving will clear the field, and on how
    /// many books. Nil for a field that will be left alone or given a value.
    public func note(for field: BulkField) -> String? {
        guard field != .tags, let value = values[field] else { return nil }
        let isBlank = field.takesSeveral ? NameListText.names(from: value).isEmpty : value.trimmed.isEmpty
        guard isBlank else { return nil }
        return "Will be cleared on \(books.count == 1 ? "1 book" : "\(books.count) books")"
    }
}

/// One line of the "Read" list: a reading of the book, as the day it was finished.
public struct ReadingLine: Equatable, Identifiable, Sendable {
    /// The id of the reading.
    public var id: Int64
    /// "12 Jan 2026" (as the Mac writes a short date), or "Date unknown".
    public var text: String
    /// The day, when it is known: what the line's date picker starts at.
    public var date: Date?
    /// The name for a reading that is not the owner's, a removed person's too; nil for the owner's.
    public var who: String?

    public init(
        _ reading: Reading, names: [Int64: String] = [:], locale: Locale = .current, timeZone: TimeZone = .current
    ) {
        id = reading.id
        who = reading.patronId.map { names[$0] ?? Self.someoneElse }
        date = reading.finished
        text = reading.finished.map { Self.dayText($0, locale: locale, timeZone: timeZone) } ?? Self.unknownText
    }

    public static let unknownText = "Date unknown"
    public static let someoneElse = "Someone else"

    /// The line as read out and shown: the day, then "· Maya" for a reading that is not the owner's.
    public var shown: String { who.map { "\(text) · \($0)" } ?? text }

    public static func dayText(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone))
    }
}

/// What the popover of "Add a Reading…" and "Set Date…" holds until it is confirmed: a day,
/// and whether the date is unknown. Nothing is written until the person confirms.
public struct ReadingDraft: Equatable, Sendable {
    public var day: Date
    public var isUnknown = false

    public init(day: Date = Date(), isUnknown: Bool = false) {
        self.day = day
        self.isUnknown = isUnknown
    }

    /// The day to write; nil when the date is unknown.
    public var chosen: Date? { isUnknown ? nil : day }
}

import Foundation
import VoxCarrelCore

// What the view of one series shows of Audible's list of it (plan 9, Task 4). SV2, SV3,
// SV5, SV11. Everything here is worked out from plain values: nothing is read or asked.

/// What is said above the books of a series about Audible's list of it.
public struct SeriesHeader: Equatable, Sendable {
    /// "9 of 27 on Audible's list", or "Not checked against Audible". Empty for the
    /// moment between choosing a series and its books being read.
    public var summary: String
    /// "A Jack Ryan Novel (publication order) · Audible US · checked 23 Nov 2026"; nil
    /// for a series that has not been checked.
    public var source: String?
    /// Each a line: "3 books are numbered differently on Audible.", "1 book is not on
    /// Audible's list.", "2 hidden". Only those there is something to say for.
    public var notes: [String]
    /// Whether Check Series applies: Audible is on as a lookup source, a library is
    /// open, and nothing is running or in the way.
    public var canCheck: Bool
    /// Whether the books numbered differently can be given Audible's numbers now.
    public var canUseAudibleNumbers: Bool
    public var canUnlink: Bool
    /// Whether the hidden entries are shown among the missing ones (`AppModel.showsHiddenMissing`).
    public var showsHidden: Bool
    /// Whether the series has been checked: there is a list to check again or unlink.
    public var isLinked: Bool
    /// How many entries of the list are hidden: whether there is anything for
    /// "Show Hidden" to show.
    public var hiddenCount: Int

    /// What the button that takes the list's numbers says: "Use Audible's Numbers".
    public var numbersTitle = "Use Audible's Numbers"
    /// The sources the series can be checked against by hand, in the order they are
    /// asked; empty when there is no choice: one source may be asked, and the list, if
    /// there is one, is its own.
    public var sourceChoices: [SeriesSourceChoice] = []
    /// For a list kept because an earlier source was passed over: whose it is and why.
    public var fallbackNote: String?
    /// What the menu of `sourceChoices` is called.
    public static let sourceChoicesTitle = "Check On"

    /// What the button that asks Audible says: a series that has a list is checked again.
    public var checkTitle: String {
        isLinked ? "Check Again" : "Check Series"
    }
}

/// One of the Audible series the owner is asked to choose between.
public struct SeriesChoice: Identifiable, Equatable, Sendable {
    /// The store and the series' own ID: what `AppModel.chooseSeries` is given.
    public var id: String
    public var title: String
    /// "Audible US · your books are numbers 1, 2 and 6 here": the numbers the books
    /// have in this series.
    public var detail: String
}

/// What the inspector shows of the one selected book that the library does not have.
public struct MissingBookInfo: Equatable, Sendable {
    public var title: String
    /// "Tidewater Chronicles #4": the owner's name for the series, with Audible's number.
    public var seriesText: String
    /// "Ines Calloway, A. N. Other"; empty when Audible names none.
    public var authorsText: String
    public var narratorsText: String
    /// "10h 15m"; empty when Audible gives no length.
    public var lengthText: String
    /// Where the list came from: "Audible US".
    public var storeText: String
    /// Why the book is shown at all.
    public var note: String
    /// Whether the owner has hidden it: Hide is then Show.
    public var isHidden: Bool
    /// Whether it can be added or hidden now: nothing is running or in the way.
    public var canChange: Bool
    /// Whether it can be added as a book owned on Audible: only from Audible's list.
    public var canAdd = true
    /// "Show on Audible", or "Show on Wikidata".
    public var showTitle = "Show on Audible"

    /// What the action that hides it says: a hidden book is shown again.
    public var hideTitle: String {
        isHidden ? "Show" : "Hide"
    }
}

/// The three things that can be done with a book the library does not have, as a
/// context menu offers them.
public struct MissingActions: Equatable, Sendable {
    /// Add as Audible Book.
    public var canAdd: Bool
    /// Show on Audible.
    public var canShow: Bool
    /// "Show on Audible", or "Show on Wikidata".
    public var showTitle = "Show on Audible"
    /// Hide, or Show.
    public var canSetHidden: Bool
    /// "Hide", or "Show" for a book that is hidden.
    public var hideTitle: String
    /// Whether the book is hidden now.
    public var isHidden: Bool
}

/// A source a series can be checked against by hand.
public struct SeriesSourceChoice: Identifiable, Equatable, Sendable {
    public var id: SeriesSource
    /// "Check on Audible", "Check on Hardcover", "Check on Wikidata"
    public var title: String
    /// Whether the series' list is this source's.
    public var isCurrent: Bool

    public init(id: SeriesSource, isCurrent: Bool) {
        self.id = id
        title = "Check on \(id.title)"
        self.isCurrent = isCurrent
    }
}

/// A book of a library series, as Check Series asks Audible about it.
public struct SeriesCheckBook: Equatable, Sendable {
    public var id: Int64
    public var title: String
    /// The book's first author; nil when it has none.
    public var author: String?
    /// The owner's number for it in the series.
    public var number: String?
    /// Its Audible ID, when it has one: its own ASIN, or that of an Audible copy.
    public var asin: String?
    /// Its ISBN, as the owner has it; nil when it has none.
    public var isbn: String?

    public init(id: Int64, title: String, author: String?, number: String?, asin: String?) {
        self.id = id
        self.title = title
        self.author = author
        self.number = number
        self.asin = asin
    }
}

/// The series the rows are the books of, and what the catalogue holds about it.
public struct ShownSeries: Equatable, Sendable {
    /// The series' name, exactly as the sidebar has it.
    public var name: String
    /// Nil when the series has not been checked against Audible.
    public var completeness: SeriesCompleteness?
    /// Every library book of the series, whatever a search has narrowed the rows to.
    public var bookIds: Set<Int64>

    public init(name: String, completeness: SeriesCompleteness?, bookIds: Set<Int64>) {
        self.name = name
        self.completeness = completeness
        self.bookIds = bookIds
    }
}

/// The library's books for a sidebar item and, when the item is one series, what the
/// catalogue holds about that series: read together, so that they agree.
public struct ShownBooks: Equatable, Sendable {
    public var rows: [BookRow]
    public var series: ShownSeries?
    /// For each row that stands for a book the library does not have and is not of
    /// `series` (a line of Up Next): the series it is missing from, by the row's id.
    public var missingLinks: [Int64: SeriesLink]
    /// How many highlights each book of the library has, whether or not it is among
    /// the rows; books with none are not in it.
    public var highlightCounts: [Int64: Int] = [:]

    public init(rows: [BookRow], series: ShownSeries?, missingLinks: [Int64: SeriesLink] = [:]) {
        self.rows = rows
        self.series = series
        self.missingLinks = missingLinks
    }
}

/// What Audible answered for one book that was asked about.
struct SeriesAnswer: Equatable, Sendable {
    /// The series Audible lists the book in, each with the book's number in it; empty
    /// when it lists none, or not the book.
    var refs: [AudibleSeriesRef]
}

/// An Audible series that some of the books asked about are in.
struct SeriesFound: Equatable, Sendable {
    /// The series; its `number` is nil.
    var ref: AudibleSeriesRef
    /// How many of the books asked about are in it.
    var count: Int
    /// The numbers those books have in this series, as Audible numbers them, in series
    /// order; nil for a book Audible gives no number here. Not the owner's own numbers:
    /// the same books are numbered differently in another order of the series.
    var numbers: [String?]
}

/// The series the owner is being asked to choose between, and what they are for.
struct PendingSeriesChoice: Equatable, Sendable {
    /// The library series that was being checked.
    var name: String
    /// One source's series, the likeliest first.
    var candidates: [SeriesCandidate]
    /// The sources passed over before the one whose series these are.
    var passed: [SeriesPass] = []
    /// How the check was planned: `.chosen` when the owner asked for this source.
    var origin: SeriesLinkOrigin = .first
}

/// One of Wikidata's series that a library series may be, with how many of the
/// library's books of the series are in it.
struct WikidataFound: Equatable, Sendable {
    var series: WikidataSeries
    var held: Int
}

enum SeriesRows {
    // MARK: SV5 Rows

    /// The id of the row that stands for a stored entry: the entry's own id, negative,
    /// so that it is no book's and no other entry's.
    static func rowId(forEntry id: Int64) -> Int64 {
        -abs(id)
    }

    /// The details a missing entry would have as a book of the library: Audible's
    /// title, authors, narrators, length and ID, under the owner's own name for the
    /// series, with Audible's number.
    static func metadata(for entry: SeriesEntry, link: SeriesLink) -> BookMetadata {
        var metadata = BookMetadata(title: entry.preferred.title, authors: entry.preferred.authors)
        metadata.narrators = entry.preferred.narrators
        metadata.series = link.seriesName
        metadata.seriesNumber = entry.number?.trimmedOrNil
        // Another source's id for the book is no Audible ID.
        if link.source == .audible { metadata.asin = entry.preferred.id.trimmedOrNil }
        metadata.durationSeconds = entry.preferred.minutes.map { Double($0) * 60 }
        return metadata
    }

    /// The row that stands for a missing entry: a book with no files, no cover and no
    /// copies anywhere, which is in no library.
    static func row(for missing: MissingEntry, link: SeriesLink) -> BookRow {
        // Dated when the list was checked: the same every time the row is made.
        let book = Book(metadata: metadata(for: missing.entry, link: link), dateAdded: link.checkedAt)
        var row = BookRow(
            id: rowId(forEntry: missing.id), book: book, hasAudio: false, hasEbook: false, formats: [], coverURL: nil,
            hasWriteProblem: false, hasFiles: false, missing: missing)
        row.missingListOwner = link.source.title
        return row
    }

    /// A book's page at Hardcover, from Hardcover's name for it in an address: lower
    /// case letters, digits and hyphens. Nil for anything else, which is no such name.
    static func hardcoverPage(forBook slug: String) -> URL? {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        guard !slug.isEmpty, slug.count < 200, slug.allSatisfy(allowed.contains) else { return nil }
        return URL(string: "https://hardcover.app/books/" + slug)
    }

    /// One row for each missing entry that is not hidden, and for the hidden ones too
    /// when they are shown, in the list's order. None for a series that is not linked.
    static func rows(of completeness: SeriesCompleteness?, showingHidden: Bool) -> [BookRow] {
        guard let completeness else { return [] }
        return completeness.missing
            .filter { showingHidden || !$0.isHidden }
            .map { row(for: $0, link: completeness.link) }
    }

    // MARK: What a book's own row says

    static let notOnList = "Not on Audible's list"

    /// What a book of the series says on its own row of how it stands with Audible's
    /// list: Audible's number for a book that Audible numbers differently, or that the
    /// list does not have it. Nil for any other book, and for a missing row.
    static func note(forBook id: Int64, in completeness: SeriesCompleteness?) -> String? {
        guard let completeness, id > 0 else { return nil }
        let source = completeness.link.source
        if let number = completeness.numberDifferences[id]?.trimmedOrNil { return "\(source.title): #\(number)" }
        guard completeness.notInList.contains(id) else { return nil }
        return source == .audible ? notOnList : "Not on \(source.title)'s list"
    }

    /// The rows, each book's with its note as the list stands now.
    static func annotated(_ rows: [BookRow], with completeness: SeriesCompleteness?) -> [BookRow] {
        rows.map { row in
            var row = row
            row.seriesNote = row.isMissing ? nil : note(forBook: row.id, in: completeness)
            return row
        }
    }

    static let missingNote = "This book is on Audible's list for the series and is not in your library."

    /// SV8: a missing entry in the words the inspector shows.
    static func info(for missing: MissingEntry, link: SeriesLink, canChange: Bool) -> MissingBookInfo {
        let row = row(for: missing, link: link)
        guard link.source == .audible else {
            return MissingBookInfo(
                title: row.book.title, seriesText: row.seriesText, authorsText: row.authorsText,
                narratorsText: "", lengthText: "", storeText: link.source.title,
                note: "This book is on \(link.source.title)'s list for the series and is not in your library.",
                isHidden: missing.isHidden, canChange: canChange, canAdd: false, showTitle: "Show on \(link.source.title)")
        }
        return MissingBookInfo(
            title: row.book.title, seriesText: row.seriesText, authorsText: row.authorsText,
            narratorsText: row.book.narrators.joined(separator: ", "), lengthText: row.lengthText,
            storeText: link.store.map(storeName) ?? link.source.title, note: missingNote, isHidden: missing.isHidden, canChange: canChange)
    }

    // MARK: SV11 The header

    static let notChecked = "Not checked against Audible"

    /// What is said while the series' books are still being read: nothing yet.
    static func loadingHeader(showsHidden: Bool) -> SeriesHeader {
        SeriesHeader(
            summary: "", source: nil, notes: [], canCheck: false, canUseAudibleNumbers: false, canUnlink: false,
            showsHidden: showsHidden, isLinked: false, hiddenCount: 0)
    }

    /// - Parameters:
    ///   - completeness: What the catalogue holds for the series; nil when it is not linked.
    ///   - canCheck: Whether Audible may be asked now.
    ///   - canChange: Whether the library may be changed now: nothing is running or in the way.
    ///   - hasEdits: Whether a book of the series has edits that are not saved.
    static func header(
        _ completeness: SeriesCompleteness?, canCheck: Bool, canChange: Bool, hasEdits: Bool, showsHidden: Bool,
        locale: Locale = .current, timeZone: TimeZone = .current
    ) -> SeriesHeader {
        guard let completeness else {
            return SeriesHeader(
                summary: notChecked, source: nil, notes: [], canCheck: canCheck, canUseAudibleNumbers: false,
                canUnlink: false, showsHidden: showsHidden, isLinked: false, hiddenCount: 0)
        }
        let link = completeness.link
        let day = link.checkedAt.formatted(
            Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone))
        let hidden = completeness.missing.filter(\.isHidden).count
        var notes: [String] = []
        let whose = link.source.title
        let differing = completeness.numberDifferences.count
        if differing > 0 {
            notes.append(
                differing == 1
                    ? "1 book is numbered differently on \(whose)."
                    : "\(differing) books are numbered differently on \(whose).")
        }
        let unlisted = completeness.notInList.count
        if unlisted > 0 {
            notes.append(
                unlisted == 1 ? "1 book is not on \(whose)'s list." : "\(unlisted) books are not on \(whose)'s list.")
        }
        if hidden > 0 { notes.append("\(hidden) hidden") }
        var header = SeriesHeader(
            summary: "\(completeness.ownedCount) of \(completeness.totalCount) on \(whose)'s list",
            source: "\(link.sourceSeriesTitle) · \(link.store.map(storeName) ?? whose) · checked \(day)",
            notes: notes, canCheck: canCheck,
            // SV10
            canUseAudibleNumbers: canChange && differing > 0 && !hasEdits,
            canUnlink: canChange, showsHidden: showsHidden, isLinked: true, hiddenCount: hidden,
            numbersTitle: "Use \(whose)'s Numbers")
        header.fallbackNote = SeriesCheck.headerNote(for: link)
        return header
    }

    /// "Audible US", "Audible UK", "Audible Australia"
    static func storeName(_ store: AudibleStore) -> String {
        "Audible \(store.shortTitle)"
    }

    // MARK: SV2 Asking

    /// The most books of a series that Audible is asked about.
    static let askLimit = 5

    /// SV2: the books to ask about, in the order to ask: those with an Audible ID
    /// first, then by the owner's number, then by id. No more than `askLimit`.
    static func booksToAsk(_ books: [SeriesCheckBook]) -> [SeriesCheckBook] {
        let ordered = books.sorted { a, b in
            let known = (a.asin?.trimmedOrNil != nil, b.asin?.trimmedOrNil != nil)
            if known.0 != known.1 { return known.0 }
            let byNumber = BookSort.compareSeriesNumbers(a.number, b.number)
            if byNumber != .orderedSame { return byNumber == .orderedAscending }
            return a.id < b.id
        }
        return Array(ordered.prefix(askLimit))
    }

    /// What tells one Audible series from another: its store and its own ID. Also a
    /// choice's id.
    /// What names one of Wikidata's series among the choices.
    static func choiceId(_ series: WikidataSeries) -> String {
        "wikidata:\(series.id)"
    }

    /// One of Wikidata's series as a choice: "Wikidata · 14 books · series of novels by
    /// Ann Author · 3 of your books are here".
    static func choice(for found: WikidataFound) -> SeriesChoice {
        choice(for: WikidataSeriesSource.candidate(found))
    }

    /// A series a source has, as the owner is offered it. Audible's says the numbers
    /// their books have in it; any other's how many books it holds, what the source
    /// says it is, and how many of theirs are in it.
    static func choice(for candidate: SeriesCandidate) -> SeriesChoice {
        if candidate.source == .audible {
            return choice(for: SeriesFound(
                ref: AudibleSeriesSource.ref(candidate), count: candidate.held, numbers: candidate.numbers))
        }
        var facts = [candidate.source.title]
        if let count = candidate.known?.editions.count { facts.append(count == 1 ? "1 book" : "\(count) books") }
        if let about = candidate.about?.trimmedOrNil { facts.append(about) }
        switch candidate.held {
        case 0: facts.append("none of your books is here")
        case 1: facts.append("1 of your books is here")
        default: facts.append("\(candidate.held) of your books are here")
        }
        return SeriesChoice(id: candidate.choiceId, title: candidate.title, detail: facts.joined(separator: " · "))
    }

    /// Wikidata's series to choose between, the one that holds most of these titles
    /// first; those that hold as many stay in the order Wikidata's answer was ranked.
    static func wikidataChoices(_ series: [WikidataSeries], titles: [String]) -> [WikidataFound] {
        let own = Set(titles.map(WikidataSeriesProvider.key).filter { !$0.isEmpty })
        let found = series.map { one in
            WikidataFound(series: one, held: Set(one.books.map { WikidataSeriesProvider.key($0.title) }).intersection(own).count)
        }
        return found.enumerated().sorted { a, b in
            a.element.held != b.element.held ? a.element.held > b.element.held : a.offset < b.offset
        }.map(\.element)
    }

    static func choiceId(_ ref: AudibleSeriesRef) -> String {
        "\(ref.store.rawValue):\(ref.id)"
    }

    /// SV2: whether the answers so far agree on one series, so that no more books need
    /// be asked about: at least two books were found in a series, and every answer
    /// that found any names the same single one. (One answer alone is not agreement:
    /// the first book asked about may be the one Audible files somewhere else.)
    static func agree(_ answers: [SeriesAnswer]) -> Bool {
        let found = answers.filter { !$0.refs.isEmpty }
        guard found.count >= 2, found.allSatisfy({ $0.refs.count == 1 }) else { return false }
        return Set(found.flatMap { $0.refs.map(choiceId) }).count == 1
    }

    // MARK: SV3 Which series

    /// SV3: every series found, the one that holds the most of the books first; then
    /// by title, then by store and ID. The same whatever order the answers came in.
    static func tally(_ answers: [SeriesAnswer]) -> [SeriesFound] {
        var found: [String: SeriesFound] = [:]
        for answer in answers {
            // A series named twice for one book holds that book once.
            var seen: Set<String> = []
            for ref in answer.refs where seen.insert(choiceId(ref)).inserted {
                var series = ref
                series.number = nil
                var entry = found[choiceId(ref)] ?? SeriesFound(ref: series, count: 0, numbers: [])
                // Of two spellings of its title, the one that sorts first: no order of answers decides.
                if series.title < entry.ref.title { entry.ref.title = series.title }
                entry.count += 1
                entry.numbers.append(ref.number?.trimmedOrNil)
                found[choiceId(ref)] = entry
            }
        }
        return found.values
            .map { entry in
                var entry = entry
                entry.numbers.sort { BookSort.compareSeriesNumbers($0, $1) == .orderedAscending }
                return entry
            }
            .sorted { a, b in
                if a.count != b.count { return a.count > b.count }
                let byTitle = a.ref.title.localizedStandardCompare(b.ref.title)
                if byTitle != .orderedSame { return byTitle == .orderedAscending }
                return choiceId(a.ref) < choiceId(b.ref)
            }
    }

    /// SV3: the series to use without asking: the one that alone holds the most of the
    /// books asked about. Nil when two tie for that, and when none was found.
    /// `found` is in `tally`'s order.
    static func clearChoice(_ found: [SeriesFound]) -> AudibleSeriesRef? {
        guard let first = found.first else { return nil }
        if found.count > 1, found[1].count >= first.count { return nil }
        return first.ref
    }

    /// SV3: a series as the owner is offered it, with the numbers their books have in it.
    static func choice(for found: SeriesFound) -> SeriesChoice {
        let numbers = found.numbers.compactMap { $0 }
        // Two copies of one book have one number between them.
        var seen: Set<String> = []
        let different = numbers.filter { seen.insert($0).inserted }
        let books: String
        if numbers.count < found.numbers.count || numbers.isEmpty {
            books = found.count == 1 ? "1 of your books is here" : "\(found.count) of your books are here"
        } else if numbers.count == 1 {
            books = "your book is number \(numbers[0]) here"
        } else if different.count == 1 {
            books = "your books are number \(different[0]) here"
        } else {
            books = "your books are numbers \(AppModel.list(different)) here"
        }
        return SeriesChoice(
            id: choiceId(found.ref), title: found.ref.title, detail: "\(storeName(found.ref.store)) · \(books)")
    }
}

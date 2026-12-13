import Foundation

/// Whose list of a series the library holds. In the order they are asked.
public enum SeriesSource: String, Codable, Sendable, CaseIterable {
    case audible, hardcover, wikidata

    public var title: String {
        switch self {
        case .audible: "Audible"
        case .hardcover: "Hardcover"
        case .wikidata: "Wikidata"
        }
    }
}

/// How a series' list came to be its list.
public enum SeriesLinkOrigin: String, Codable, Sendable {
    /// From the first source that could be asked.
    case first
    /// From a source the owner chose by hand.
    case chosen
    /// From a later source, an earlier one having been passed over.
    case fallback
}

/// Why a source was passed over when a series was checked.
public enum SeriesPassReason: String, Codable, Sendable {
    case notReached, refused, unreadable, noSeries, emptyList, noMatch, needsLinking
}

/// A source that was passed over, and why.
public struct SeriesPass: Equatable, Sendable {
    public var source: SeriesSource
    public var reason: SeriesPassReason

    public init(source: SeriesSource, reason: SeriesPassReason) {
        self.source = source
        self.reason = reason
    }

    /// As a link stores it: "audible:notReached".
    var stored: String { source.rawValue + ":" + reason.rawValue }

    /// Nil for anything `stored` did not write.
    init?(stored: String?) {
        guard let parts = stored?.split(separator: ":", omittingEmptySubsequences: false), parts.count == 2,
              let source = SeriesSource(rawValue: String(parts[0])), let reason = SeriesPassReason(rawValue: String(parts[1]))
        else { return nil }
        self.init(source: source, reason: reason)
    }
}

/// A source's list of a series: every edition of every book of it, in the source's order.
public struct SeriesList: Equatable, Sendable {
    public var source: SeriesSource
    /// The source's own id and title for the series.
    public var id: String
    public var title: String
    /// The Audible store an Audible list is from; nil for any other source.
    public var store: AudibleStore?
    public var editions: [SeriesEdition]
    /// Whether editions with the same number are one book, as Audible's are.
    public var folds: Bool

    public init(source: SeriesSource, id: String, title: String, store: AudibleStore?, editions: [SeriesEdition], folds: Bool) {
        self.source = source
        self.id = id
        self.title = title
        self.store = store
        self.editions = editions
        self.folds = folds
    }
}

/// A series of the library tied to the series a source lists it as.
public struct SeriesLink: Equatable, Sendable {
    /// Whose list it is.
    public var source: SeriesSource
    /// The library's own name for the series.
    public var seriesName: String
    /// The source's own id and title for the series.
    public var sourceSeriesId: String
    public var sourceSeriesTitle: String
    /// The Audible store an Audible list is from; nil for any other source.
    public var store: AudibleStore?
    public var checkedAt: Date
    public var origin: SeriesLinkOrigin
    /// For a fallback: the source that was passed over, and why.
    public var fellFrom: SeriesPass?

    public init(
        seriesName: String, sourceSeriesId: String, sourceSeriesTitle: String, store: AudibleStore?, checkedAt: Date,
        source: SeriesSource = .audible, origin: SeriesLinkOrigin = .first, fellFrom: SeriesPass? = nil
    ) {
        self.source = source
        self.seriesName = seriesName
        self.sourceSeriesId = sourceSeriesId
        self.sourceSeriesTitle = sourceSeriesTitle
        self.store = store
        self.checkedAt = checkedAt
        self.origin = origin
        self.fellFrom = origin == .fallback ? fellFrom : nil
    }
}

/// A book of Audible's list that the library does not have.
public struct MissingEntry: Identifiable, Equatable, Sendable {
    /// The stored entry's row id.
    public var id: Int64
    public var entry: SeriesEntry
    public var isHidden: Bool

    public init(id: Int64, entry: SeriesEntry, isHidden: Bool) {
        self.id = id
        self.entry = entry
        self.isHidden = isHidden
    }
}

/// How much of a series the library has, by Audible's list of it.
public struct SeriesCompleteness: Equatable, Sendable {
    public var link: SeriesLink
    /// The entries the library has.
    public var ownedCount: Int
    /// The entries, hidden ones left out.
    public var totalCount: Int
    /// In series order; hidden ones included, flagged.
    public var missing: [MissingEntry]
    /// For each book numbered differently on Audible, Audible's number.
    public var numberDifferences: [Int64: String]
    /// The library's books of the series that the list does not include, by id.
    public var notInList: [Int64]

    public init(
        link: SeriesLink, ownedCount: Int, totalCount: Int, missing: [MissingEntry],
        numberDifferences: [Int64: String], notInList: [Int64]
    ) {
        self.link = link
        self.ownedCount = ownedCount
        self.totalCount = totalCount
        self.missing = missing
        self.numberDifferences = numberDifferences
        self.notInList = notInList
    }
}

/// Why a series' list could not be stored or changed. Nothing was changed.
public enum SeriesListError: Error, Equatable, Sendable {
    /// The list has no books: it would put nothing in place of what is stored.
    case emptyList
    /// No book of the library is in the series.
    case noBooks
    /// No stored entry has this id.
    case entryNotFound(Int64)
}

extension SeriesList {
    /// Audible's list of a series, as any source's.
    public init(_ list: AudibleSeriesList) {
        self.init(
            source: .audible, id: list.ref.id, title: list.ref.title, store: list.ref.store, editions: list.editions,
            folds: true)
    }
}

extension LibraryService {
    /// Every book of a series, with files or without, by id: each with its own ASIN and
    /// the item IDs of its Audible copies.
    ///
    /// A series is what the sidebar lists as one: the books whose series is exactly
    /// `name`. A blank name is no series.
    public func librarySeriesBooks(named name: String) throws -> [LibrarySeriesBook] {
        guard !name.isBlank else { return [] }
        let books = try store.books(where: .series, equals: name).compactMap { book -> LibrarySeriesBook? in
            guard let id = book.id else { return nil }
            var seen: Set<String> = []
            let own = [book.asin] + book.externalCopies.filter { $0.kind == .audible }.map(\.itemId)
            let asins = own.compactMap { $0?.nonBlank }.filter { seen.insert(SeriesMatch.tidyASIN($0)).inserted }
            return LibrarySeriesBook(
                id: id, title: book.title, number: book.seriesNumber?.nonBlank, asins: asins, isbn: book.isbn?.nonBlank)
        }
        return books.sorted { $0.id < $1.id }
    }

    /// Stores Audible's list of a series, folded to one entry for each number and
    /// preferring the editions the library's books of that series have, in place of
    /// any link and list the series had. An entry that was hidden stays hidden while
    /// the list still has it: under the same number, or with the same preferred edition.
    /// A number says which book only within one Audible series: when the list is of
    /// another series than the one stored (another ID, or another store), only the
    /// same preferred edition keeps an entry hidden.
    ///
    /// A link whose series no book is in any more is deleted on the way. Not an
    /// undoable operation, and the one recorded is left as it is. No file is touched.
    ///
    /// - Throws: `SeriesListError.emptyList` for a list with no books, which is also
    ///   what a store that does not know the series answers: it never replaces what is
    ///   stored. `SeriesListError.noBooks` when no book is in the series. Nothing has
    ///   changed then.
    public func saveSeriesList(_ list: AudibleSeriesList, forSeries name: String, now: Date) throws {
        try saveSeriesList(SeriesList(list), forSeries: name, now: now, origin: .first, fellFrom: nil)
    }

    /// Stores a source's list of a series, as Audible's is stored, with how it came to
    /// be the series' list. What was passed over is kept only for a fallback.
    ///
    /// Hardcover's list is stored with "hardcover" for a store, which is no Audible
    /// store: a version of the app that does not know Hardcover reads the series as not
    /// checked, and offers nothing that takes its ids for Audible's.
    public func saveSeriesList(
        _ list: SeriesList, forSeries name: String, now: Date, origin: SeriesLinkOrigin, fellFrom: SeriesPass?
    ) throws {
        let books = try librarySeriesBooks(named: name)
        let entries = SeriesMatch.entries(from: list.editions, preferring: Set(books.flatMap(\.asins)), folding: list.folds)
        guard !entries.isEmpty else { throw SeriesListError.emptyList }
        guard !books.isEmpty else { throw SeriesListError.noBooks }

        // Wikidata's lists have always been stored under the first Audible store, which
        // versions that know Wikidata expect; a source they do not know is not.
        let storeName: String = switch list.source {
        case .audible: (list.store ?? .us).rawValue
        case .wikidata: AudibleStore.us.rawValue
        case .hardcover: list.source.rawValue
        }
        let link = SeriesLinkRecord(
            id: nil, seriesKey: name, seriesName: name, audibleSeriesId: list.id,
            audibleSeriesTitle: list.title, store: storeName, checkedAt: now, source: list.source.rawValue,
            origin: origin.rawValue, fellFrom: origin == .fallback ? fellFrom?.stored : nil)
        let idsNow = Set(entries.flatMap(\.ids).map(SeriesMatch.tidyASIN))
        try store.replaceSeriesList(link: link, entries: entries.map(SeriesEntryRecord.init)) { was, before, now in
            let sameSeries = was.store == link.store && was.source == link.source
                && SeriesMatch.tidyASIN(was.audibleSeriesId) == SeriesMatch.tidyASIN(link.audibleSeriesId)
            // A number tells one entry from another only in a list that folds editions
            // into one entry a number: in any other, two books may share one.
            if sameSeries, list.folds, SeriesMatch.sameNumber(before.number, now.number) { return true }
            guard let was = before.asins.first, let isNow = now.asins.first else { return false }
            if SeriesMatch.tidyASIN(was) == SeriesMatch.tidyASIN(isNow) { return true }
            // Hardcover's list has one work at a place, and may come to know the work
            // by another copy of it: the place then says which it was.
            return sameSeries && list.source == .hardcover && !idsNow.contains(SeriesMatch.tidyASIN(was))
                && before.number != nil && SeriesMatch.sameNumber(before.number, now.number)
        }
    }

    /// Stores Wikidata's list of a series in place of any link and list the series had,
    /// as Audible's is stored: each book of it is an entry, known by Wikidata's id for
    /// it, and is matched to the library's books by its title, there being no Audible
    /// ID to go by. A book Wikidata gives no number comes after those it numbers.
    public func saveSeriesList(_ series: WikidataSeries, forSeries name: String, now: Date) throws {
        try saveSeriesList(SeriesList(series), forSeries: name, now: now, origin: .first, fellFrom: nil)
    }

    /// How much of a series the library has, by the list stored for it and the
    /// library's books as they are now. Nil when the series is not linked. Asks nothing
    /// of the network.
    ///
    /// A book that is a second copy of one the list already counts as owned (it holds
    /// an ASIN of that entry, or goes by one of its titles) is not reported as missing
    /// from the list.
    ///
    /// An entry no book of the series matched is still owned when any book of the
    /// library holds one of its ASINs (its own, or an Audible copy's), whatever series
    /// that book is filed under: the book stays where it is, and is no book of this
    /// series. A title alone counts for books of the series, and for a book filed
    /// under no series that is by an author of the series' own books: so a series can
    /// be made up of files on this Mac and books owned on Audible and on Kindle, whether
    /// or not each was given the series' name.
    ///
    /// An entry whose title is the title of an entry the library has (an edition with
    /// no number, listed beside the numbered one) is the same book again: it is not
    /// missing, and is not counted.
    /// The books the library lacks of every series that has been checked, in one list:
    /// series by name, each series' books in its own order, those the owner has hidden
    /// left out. Only what a list says is missing is here: a series that was never
    /// checked has nothing known to be missing. A series none of whose books is to be
    /// seen (all of them hidden) is left out, so that its name is not given away.
    public func missingFromSeries() throws -> [(entry: MissingEntry, link: SeriesLink)] {
        var all: [(entry: MissingEntry, link: SeriesLink)] = []
        for key in try store.seriesListKeys() {
            guard !(try librarySeriesBooks(named: key)).isEmpty,
                  let completeness = try seriesCompleteness(forSeries: key)
            else { continue }
            for entry in completeness.missing where !entry.isHidden { all.append((entry, completeness.link)) }
        }
        return all
    }

    public func seriesCompleteness(forSeries name: String) throws -> SeriesCompleteness? {
        guard let stored = try store.seriesList(key: name) else { return nil }
        let source = SeriesSource(rawValue: stored.link.source) ?? .audible
        // An Audible list is of one store, and is nothing without it.
        let audibleStore = AudibleStore(rawValue: stored.link.store)
        if source == .audible, audibleStore == nil { return nil }
        let link = SeriesLink(
            seriesName: stored.link.seriesName, sourceSeriesId: stored.link.audibleSeriesId,
            sourceSeriesTitle: stored.link.audibleSeriesTitle, store: source == .audible ? audibleStore : nil,
            checkedAt: stored.link.checkedAt, source: source, origin: SeriesLinkOrigin(rawValue: stored.link.origin) ?? .first,
            fellFrom: SeriesPass(stored: stored.link.fellFrom))

        let books = try librarySeriesBooks(named: name)
        let result = SeriesMatch.match(stored.entries.map(\.entry), with: books)

        /// Which row an entry came from: no two rows hold the same editions.
        func key(_ entry: SeriesEntry) -> [String] { entry.ids.map(SeriesMatch.tidyASIN) }
        let rows = Dictionary(stored.entries.map { (key($0.entry), $0) }, uniquingKeysWith: { first, _ in first })
        // Owned by a book filed elsewhere. The library's ASINs are read once, and only
        // when there is an entry to look for.
        var ownedEntries = result.owned.map(\.entry)
        var unmatched = result.missing
        // Inside `BookScope.visible` the books above are those that are not hidden. An
        // entry that a hidden book is must not then be listed as missing, which would
        // name the book: it is left out altogether, neither owned nor missing.
        if BookScope.visibleOnly, !unmatched.isEmpty {
            let everyBook = try BookScope.$visibleOnly.withValue(false) {
                (ofSeries: try librarySeriesBooks(named: name), hiddenASINs: try libraryASINs(hiddenOnly: true))
            }
            let shown = Set(books.map(\.id))
            let hiddenOfSeries = everyBook.ofSeries.filter { !shown.contains($0.id) }
            let theirs = Set(SeriesMatch.match(unmatched, with: hiddenOfSeries).owned.map { key($0.entry) })
            unmatched.removeAll { entry in
                theirs.contains(key(entry))
                    || entry.ids.contains { everyBook.hiddenASINs.contains(SeriesMatch.tidyASIN($0)) }
            }
        }
        if !unmatched.isEmpty {
            let held = try libraryASINs()
            let (elsewhere, rest) = unmatched.reduce(into: ([SeriesEntry](), [SeriesEntry]())) { parts, entry in
                if entry.ids.contains(where: { held.contains(SeriesMatch.tidyASIN($0)) }) {
                    parts.0.append(entry)
                } else {
                    parts.1.append(entry)
                }
            }
            ownedEntries += elsewhere
            unmatched = rest
        }
        // Owned by a book that is filed under no series at all: a book brought in from
        // a Kindle or Audible library often names none. It counts when it has an
        // entry's title and is by an author of this series' own books, which is as sure
        // as a title can be; a book filed under another series is another book. One
        // that is hidden is neither owned nor missing here, as above.
        if !unmatched.isEmpty {
            var authors: Set<String> = []
            for book in try store.books(where: .series, equals: name) {
                if let first = book.authors.first, !KnownNames.authorKey(first).isEmpty { authors.insert(KnownNames.authorKey(first)) }
            }
            func titles(of books: [Book]) -> Set<[String]> {
                var found: Set<[String]> = []
                for book in books {
                    guard (book.series ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          let first = book.authors.first, authors.contains(KnownNames.authorKey(first))
                    else { continue }
                    let title = LookupText.comparable(book.title)
                    if !title.isEmpty { found.insert(title) }
                }
                return found
            }
            if !authors.isEmpty {
                let shownTitles = titles(of: try store.books())
                let hiddenTitles: Set<[String]> = BookScope.visibleOnly ? titles(of: try store.hiddenBooks()) : []
                func has(_ entry: SeriesEntry, in set: Set<[String]>) -> Bool {
                    entry.titles.contains { (title: String) -> Bool in set.contains(LookupText.comparable(title)) }
                }
                ownedEntries += unmatched.filter { has($0, in: shownTitles) }
                unmatched.removeAll { has($0, in: shownTitles) || has($0, in: hiddenTitles) }
            }
        }
        // The same book again, under the title of one the library has.
        let ownedTitles = Set(ownedEntries.flatMap { $0.titles.map { LookupText.comparable($0) } })
        let missing = unmatched.compactMap { entry -> MissingEntry? in
            let title = LookupText.comparable(entry.preferred.title)
            if !title.isEmpty, ownedTitles.contains(title) { return nil }
            guard let row = rows[key(entry)], let id = row.id else { return nil }
            return MissingEntry(id: id, entry: entry, isHidden: row.isHidden)
        }

        var differences: [Int64: String] = [:]
        for owned in result.owned where owned.numberDiffers {
            differences[owned.bookId] = owned.entry.number
        }

        let takenASINs = Set(result.owned.flatMap { $0.entry.ids.map(SeriesMatch.tidyASIN) })
        let takenTitles = Set(result.owned.flatMap { $0.entry.titles.map { LookupText.comparable($0) } })
        let byId = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let notInList = result.notInList.filter { id in
            guard let book = byId[id] else { return true }
            if book.asins.contains(where: { takenASINs.contains(SeriesMatch.tidyASIN($0)) }) { return false }
            let title = LookupText.comparable(book.title)
            return title.isEmpty || !takenTitles.contains(title)
        }

        return SeriesCompleteness(
            link: link, ownedCount: ownedEntries.count,
            totalCount: ownedEntries.count + missing.filter { !$0.isHidden }.count,
            missing: missing, numberDifferences: differences, notInList: notInList)
    }

    /// Every ASIN the library holds: each book's own, and the item IDs of its Audible
    /// copies, tidied for comparing. One read of the catalogue.
    /// - Parameter hiddenOnly: Only those of the hidden books.
    private func libraryASINs(hiddenOnly: Bool = false) throws -> Set<String> {
        var held: Set<String> = []
        for book in try hiddenOnly ? store.hiddenBooks() : store.books() {
            let own = [book.asin] + book.externalCopies.filter { $0.kind == .audible }.map(\.itemId)
            for asin in own.compactMap({ $0?.nonBlank }) { held.insert(SeriesMatch.tidyASIN(asin)) }
        }
        return held
    }

    /// Hides an entry of a stored list, or shows it again. Nothing else changes.
    /// - Throws: `SeriesListError.entryNotFound` when no stored entry has the id.
    public func setMissingEntry(id: Int64, hidden: Bool) throws {
        guard try store.setSeriesEntry(id: id, hidden: hidden) else { throw SeriesListError.entryNotFound(id) }
    }

    /// Forgets the link and list stored for a series; a series that has none is left
    /// as it is. A link whose series no book is in any more is deleted on the way.
    public func unlinkSeries(named name: String) throws {
        try store.deleteSeriesList(key: name)
    }

    /// One edit for each book of the series that Audible numbers differently, by book
    /// id: the book as it is, with Audible's number for its series number. Books the
    /// list does not include, books with the same number and books with no number get
    /// none. Writes nothing: saving the edits is the caller's to do.
    public func editsUsingAudibleNumbers(forSeries name: String) throws -> [BookEdit] {
        guard let differences = try seriesCompleteness(forSeries: name)?.numberDifferences else { return [] }
        return try differences.keys.sorted().compactMap { id in
            guard let book = try store.book(id: id), let number = differences[id] else { return nil }
            var edit = BookEdit(book: book)
            edit.metadata.seriesNumber = number
            return edit
        }
    }
}

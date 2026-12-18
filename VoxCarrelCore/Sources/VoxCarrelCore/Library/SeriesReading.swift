import Foundation

/// The library as the series checks read it. A run of checks (every series the sidebar
/// lists, or every series Up Next looks at) shares one, so the library is read once for
/// all of them rather than once for each. Made and used inside one scope, in a stretch
/// in which nothing is written: what it has read is not looked at again.
final class SeriesReading {
    private let store: LibraryStore
    /// Whether a series' books are found in the whole library read once (a run of
    /// checks), or asked of the catalogue one series at a time (a single check).
    private let wholeLibrary: Bool
    private var shown: [Book]?
    private var shownBySeries: [String: [Book]]?
    private var hidden: [Book]?
    private var hiddenBySeries: [String: [Book]]?
    private var held: Set<String>?
    private var heldHidden: Set<String>?
    private var titlesByAuthor: [Bool: [String: Set<[String]>]] = [:]

    init(store: LibraryStore, wholeLibrary: Bool) {
        self.store = store
        self.wholeLibrary = wholeLibrary
    }

    /// The books of the scope, read once.
    private func books() throws -> [Book] {
        if let shown { return shown }
        let read = try store.books()
        shown = read
        return read
    }

    /// The hidden books, whatever the scope, read once.
    private func hiddenBooks() throws -> [Book] {
        if let hidden { return hidden }
        let read = try store.hiddenBooks()
        hidden = read
        return read
    }

    /// The books of the scope in the series `name` (`SeriesName`), in no order.
    func books(ofSeries name: String) throws -> [Book] {
        guard wholeLibrary || shown != nil else { return try store.books(where: .series, equals: name) }
        if shownBySeries == nil { shownBySeries = Self.bySeries(try books()) }
        return SeriesName.key(name).flatMap { shownBySeries?[$0] } ?? []
    }

    /// The hidden books in the series `name` (`SeriesName`), in no order.
    func hiddenBooks(ofSeries name: String) throws -> [Book] {
        if hiddenBySeries == nil { hiddenBySeries = Self.bySeries(try hiddenBooks()) }
        return SeriesName.key(name).flatMap { hiddenBySeries?[$0] } ?? []
    }

    /// Every ASIN the scope's books hold: each book's own, and the item IDs of its
    /// Audible copies, tidied for comparing.
    func heldASINs() throws -> Set<String> {
        if let held { return held }
        let found = Self.asins(of: try books())
        held = found
        return found
    }

    /// The same of the hidden books.
    func hiddenASINs() throws -> Set<String> {
        if let heldHidden { return heldHidden }
        let found = Self.asins(of: try hiddenBooks())
        heldHidden = found
        return found
    }

    /// The comparable titles of the books with no series whose first author is one of
    /// `authors` (as `KnownNames.authorKey` gives them): of the scope's books, or of
    /// the hidden ones.
    func unseriedTitles(by authors: Set<String>, hidden: Bool) throws -> Set<[String]> {
        let byAuthor: [String: Set<[String]>]
        if let kept = titlesByAuthor[hidden] {
            byAuthor = kept
        } else {
            var found: [String: Set<[String]>] = [:]
            for book in try hidden ? hiddenBooks() : books() {
                guard (book.series ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let first = book.authors.first
                else { continue }
                let title = LookupText.comparable(book.title)
                if !title.isEmpty { found[KnownNames.authorKey(first), default: []].insert(title) }
            }
            titlesByAuthor[hidden] = found
            byAuthor = found
        }
        return authors.reduce(into: Set<[String]>()) { titles, author in titles.formUnion(byAuthor[author] ?? []) }
    }

    private static func bySeries(_ books: [Book]) -> [String: [Book]] {
        var grouped: [String: [Book]] = [:]
        for book in books {
            if let series = SeriesName.key(book.series) { grouped[series, default: []].append(book) }
        }
        return grouped
    }

    private static func asins(of books: [Book]) -> Set<String> {
        var held: Set<String> = []
        for book in books {
            let own = [book.asin] + book.externalCopies.filter { $0.kind == .audible }.map(\.itemId)
            for asin in own.compactMap({ $0?.nonBlank }) { held.insert(SeriesMatch.tidyASIN(asin)) }
        }
        return held
    }
}

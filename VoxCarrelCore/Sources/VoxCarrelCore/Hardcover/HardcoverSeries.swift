import Foundation

/// Hardcover asked which series a library series is, and what books it holds: for an
/// owner who has linked their account, with that account's keys. Nothing is changed
/// there, and nothing is asked about the account.
public struct HardcoverSeriesSource: SeriesListSource {
    let session: HardcoverSession
    let transport: any AudibleTransport

    public init(session: HardcoverSession, transport: any AudibleTransport) {
        self.session = session
        self.transport = transport
    }

    public var source: SeriesSource { .hardcover }

    /// The most series of one name that are looked into.
    static let mostNamesakes = 4
    /// As the library is read from Hardcover: a size it is known to give whole.
    static let pageSize = 100
    /// More pages than any series has: a stop for an answer that never ends.
    static let mostPages = 20

    /// Hardcover's own search, which forgives case and small slips.
    static let searchQuery = """
        query SeriesSearch($q: String!) {
          search(query: $q, query_type: "Series", per_page: 10, page: 1) { results }
        }
        """

    /// The books of one series, one row a work: a translation or a copy that has been
    /// merged into its work has a `canonical_id`, and an omnibus is a `compilation`.
    static let booksQuery = """
        query SeriesBooks($series: Int!, $limit: Int!, $offset: Int!) {
          book_series(
            where: {series_id: {_eq: $series}, book: {canonical_id: {_is_null: true}, compilation: {_eq: false}}},
            order_by: [{position: asc}, {book_id: asc}], limit: $limit, offset: $offset
          ) {
            position details
            book {
              id title slug users_count release_date
              contributions { contribution author { name } }
              default_physical_edition { isbn_13 isbn_10 }
              default_ebook_edition { isbn_13 isbn_10 }
              default_audio_edition { isbn_13 asin }
            }
          }
        }
        """

    /// The series of the very name that have books. The search is loose, and finds
    /// series whose name only has the words in it. One is the series; of several, the
    /// one that holds a book that was asked about, and failing that the owner says.
    public func find(_ query: SeriesQuery) async throws -> SeriesFinding {
        let data = try await HardcoverLibraryReader.ask(Self.searchQuery, variables: ["q": query.name], session: session, transport: transport)
        let results = (data["search"] as? [String: Any])?["results"] as? [String: Any]
        let name = Self.key(query.name)
        let named = ((results?["hits"] as? [[String: Any]]) ?? []).compactMap { hit -> SeriesCandidate? in
            guard let found = hit["document"] as? [String: Any], let title = found["name"] as? String, Self.key(title) == name,
                  let id = found["id"] as? String ?? (found["id"] as? Int).map(String.init), Int(id) != nil,
                  (found["books_count"] as? Int ?? 0) > 0
            else { return nil }
            return SeriesCandidate(source: .hardcover, id: id, title: title, about: (found["author_name"] as? String)?.nonBlank)
        }
        guard named.count > 1 else { return named.first.map(SeriesFinding.one) ?? .none }

        var read: [SeriesCandidate] = []
        for var candidate in named.prefix(Self.mostNamesakes) {
            try Task.checkCancellation()
            let list = try await self.list(candidate)
            candidate.known = list
            candidate.held = query.books.count { Self.holds(list, $0) }
            read.append(candidate)
        }
        let holding = read.filter { $0.held > 0 }
        if holding.count == 1, let one = holding.first { return .one(one) }
        return .several(read.enumerated().sorted { ($0.element.held, -$0.offset) > ($1.element.held, -$1.offset) }.map(\.element))
    }

    public func list(_ candidate: SeriesCandidate) async throws -> SeriesList {
        if let known = candidate.known { return known }
        guard let id = Int(candidate.id) else { throw HardcoverError.unreadable }
        var rows: [[String: Any]] = []
        for page in 0..<Self.mostPages {
            try Task.checkCancellation()
            let data = try await HardcoverLibraryReader.ask(
                Self.booksQuery, variables: ["series": id, "limit": Self.pageSize, "offset": page * Self.pageSize],
                session: session, transport: transport)
            guard let more = data["book_series"] as? [[String: Any]] else { throw HardcoverError.unreadable }
            rows += more
            if more.count < Self.pageSize { break }
        }
        return SeriesList(source: .hardcover, id: candidate.id, title: candidate.title, store: nil, editions: Self.editions(rows), folds: false)
    }

    // MARK: Reading the answer

    struct Work {
        var place: Double?
        var readers: Int
        var edition: SeriesEdition
    }

    /// The books of an answer, one a work, in Hardcover's order. Not every copy of a
    /// work has been merged into it there: of several at one place, the one most read
    /// is the work. A book with no place is listed only when no book has one.
    static func editions(_ rows: [[String: Any]]) -> [SeriesEdition] {
        var works = rows.enumerated().compactMap { index, row in work(row, at: index) }
        if works.contains(where: { $0.place != nil }) { works.removeAll { $0.place == nil } }
        var kept: [Work] = []
        for work in works {
            if let place = work.place, let same = kept.firstIndex(where: { $0.place == place }) {
                if work.readers > kept[same].readers { kept[same] = work }
            } else {
                kept.append(work)
            }
        }
        return kept.map(\.edition)
    }

    static func work(_ row: [String: Any], at index: Int) -> Work? {
        guard let book = row["book"] as? [String: Any], let slug = (book["slug"] as? String)?.nonBlank,
              let title = (book["title"] as? String)?.nonBlank
        else { return nil }
        let place = (row["position"] as? NSNumber)?.doubleValue
        let authors = ((book["contributions"] as? [[String: Any]]) ?? []).compactMap { made -> String? in
            guard (made["contribution"] as? String).map({ $0 == "Author" }) ?? true else { return nil }
            return ((made["author"] as? [String: Any])?["name"] as? String)?.nonBlank
        }
        var isbns: [String] = []
        for form in ["default_physical_edition", "default_ebook_edition", "default_audio_edition"] {
            let edition = book[form] as? [String: Any]
            if let isbn = (edition?["isbn_13"] as? String)?.nonBlank ?? (edition?["isbn_10"] as? String)?.nonBlank, !isbns.contains(isbn) {
                isbns.append(isbn)
            }
        }
        let edition = SeriesEdition(
            id: slug, title: title, number: place.map(number), sort: place ?? Double(1_000_000 + index),
            authors: authors.reduce(into: []) { if !$0.contains($1) { $0.append($1) } },
            releaseDate: (book["release_date"] as? String).flatMap(day), isbn: isbns.first, otherISBNs: Array(isbns.dropFirst()))
        return Work(place: place, readers: book["users_count"] as? Int ?? 0, edition: edition)
    }

    /// A place as a number is written: "1", "2.5".
    static func number(_ place: Double) -> String {
        place == place.rounded() && abs(place) < 1_000_000 ? String(Int(place)) : String(place)
    }

    /// "2010-06-01" as the start of that day, in UTC.
    static func day(_ text: String) -> Date? {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func key(_ name: String) -> String { WikidataSeriesProvider.key(name) }

    /// Whether a list has a book that was asked about: by its ISBN, or by its title.
    static func holds(_ list: SeriesList, _ book: SeriesQueryBook) -> Bool {
        let isbn = HardcoverMatching.isbn13(book.isbn)
        let title = key(book.title)
        return list.editions.contains { edition in
            if let isbn, ([edition.isbn ?? ""] + edition.otherISBNs).contains(where: { HardcoverMatching.isbn13($0) == isbn }) { return true }
            return !title.isEmpty && key(edition.title) == title
        }
    }
}

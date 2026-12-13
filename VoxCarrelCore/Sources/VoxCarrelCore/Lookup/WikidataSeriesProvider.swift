import Foundation

/// One book of a series, as Wikidata has it.
public struct WikidataSeriesBook: Equatable, Sendable {
    /// Wikidata's own id for the book, as in "Q6535598".
    public var id: String
    public var title: String
    /// Its place in the series as Wikidata writes it: "1", "4.5"; nil when it gives none.
    public var number: String?
    public var authors: [String]
    /// When it was first published, as Wikidata has it: the earliest of its dates. One
    /// known only to the month or the year is that month's or year's first day.
    public var firstDate: Date?

    public init(id: String, title: String, number: String?, authors: [String], firstDate: Date? = nil) {
        self.id = id
        self.title = title
        self.number = number
        self.authors = authors
        self.firstDate = firstDate
    }
}

/// A series as Wikidata has it, with its books in order.
public struct WikidataSeries: Equatable, Sendable {
    /// Wikidata's own id for the series.
    public var id: String
    public var title: String
    /// What Wikidata says the series is, in a few words; nil when it says nothing.
    public var about: String?
    /// In the order of their numbers; those with none come last, the earliest published
    /// first, and those with no date after them by title.
    public var books: [WikidataSeriesBook]

    public init(id: String, title: String, about: String?, books: [WikidataSeriesBook]) {
        self.id = id
        self.title = title
        self.about = about
        self.books = books
    }

    /// The series' page at Wikidata.
    public var page: URL? { URL(string: "https://www.wikidata.org/wiki/" + id) }
}

/// Asks Wikidata what books a series holds, and in what order. Wikidata is open data,
/// asked without an account, through its ordinary interface (`w/api.php`) and never its
/// query service, which is the part that is rationed and goes down: first for the
/// things that go by a name, then for those things themselves, for the books that say
/// they are in one of them, and for those books and their authors.
///
/// A book is in a series when it says so (`part of the series`) or the series says so
/// (`has part`): both are read, since Wikidata's records are kept either way. Only
/// what has a written author is taken for a book, which leaves out the television
/// series and games that share a name with one.
public struct WikidataSeriesProvider: Sendable {
    static let host = "www.wikidata.org"
    /// The most things by one name that are looked into.
    static let mostCandidates = 12
    /// The most things one request asks for by id: Wikidata takes no more.
    static let mostIds = 50
    /// The most things a search for those that make a statement is asked for.
    static let mostFound = 500
    /// The most books of one series that are looked into.
    static let mostBooks = 600
    /// The most books that are looked into for one question, whatever goes by the name.
    static let mostBooksInAll = 1_500

    private let http: any HTTPFetching

    public init(http: any HTTPFetching) {
        self.http = http
    }

    /// The series that go by `name`, with their books. Those with a book by `author`
    /// come first, then those with the most books. Empty when Wikidata has none.
    public func series(named name: String, author: String? = nil) async throws -> [WikidataSeries] {
        let found = try await things(named: name)
        return Self.ranked(try await series(amongThings: found), author: author)
    }

    /// The series the book called `title` is part of, with their books.
    public func series(ofBookTitled title: String, author: String? = nil) async throws -> [WikidataSeries] {
        let books = try await things(named: title)
        guard !books.isEmpty else { return [] }
        let records = try await records(of: books.map(\.id), props: "claims")
        // The series each says it is in; and those that say they hold one of them,
        // when it is something written.
        var ids = books.flatMap { records[$0.id]?.series.map(\.id) ?? [] }
        let written = books.map(\.id).filter { records[$0]?.authors.isEmpty == false }
        if !written.isEmpty { ids += try await things(saying: written.map { "P527=\($0)" }) }
        var seen = Set<String>()
        let found = ids.filter { seen.insert($0).inserted }.prefix(Self.mostCandidates).map { Thing(id: $0, label: $0, about: nil) }
        return Self.ranked(try await series(amongThings: Array(found)), author: author)
    }

    // MARK: Asking

    struct Thing: Equatable {
        var id: String
        /// Its name; its own id when the name is not known yet.
        var label: String
        var about: String?
    }

    /// A statement that one thing is part of, or has as a part, another.
    struct Link: Equatable {
        var id: String
        /// The place the statement gives.
        var ordinal: String?
    }

    /// What Wikidata holds about one thing, as far as a series needs it.
    struct Record: Equatable {
        var label: String?
        var about: String?
        /// What it says it has as parts.
        var parts: [Link] = []
        /// The series it says it is part of.
        var series: [Link] = []
        /// The ids of its authors.
        var authors: [String] = []
        var dates: [Date] = []
    }

    /// One request of Wikidata's interface; its answer as an object.
    private func ask(_ items: [String: String], maxBytes: Int) async throws -> [String: Any] {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = Self.host
        parts.path = "/w/api.php"
        parts.queryItems = (items.sorted { $0.key < $1.key } + [("format", "json")]).map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = parts.url else { throw LookupError.unreadable }
        let answer = try await http.get(url, headers: LookupRequest.headers, maxBytes: maxBytes, redirectHosts: [])
        guard answer.status == 200 else { throw LookupError.refused(status: answer.status) }
        guard let object = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any] else { throw LookupError.unreadable }
        return object
    }

    /// The things Wikidata knows by a name: books, series, and much else.
    func things(named name: String) async throws -> [Thing] {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return [] }
        let object = try await ask([
            "action": "wbsearchentities", "search": name, "language": "en", "uselang": "en", "type": "item",
            "limit": String(Self.mostCandidates),
        ], maxBytes: 1_000_000)
        guard let list = object["search"] as? [[String: Any]] else { throw LookupError.unreadable }
        return list.compactMap { item in
            guard let id = item["id"] as? String, Self.isId(id) else { return nil }
            return Thing(id: id, label: (item["label"] as? String) ?? id, about: item["description"] as? String)
        }
    }

    /// The ids of the things that make any of these statements, each as "P179=Q42".
    func things(saying statements: [String]) async throws -> [String] {
        guard !statements.isEmpty else { return [] }
        let object = try await ask([
            "action": "query", "list": "search", "srsearch": "haswbstatement:" + statements.joined(separator: "|"),
            "srlimit": String(Self.mostFound), "srnamespace": "0", "srprop": "",
        ], maxBytes: 2_000_000)
        guard let query = object["query"] as? [String: Any], let list = query["search"] as? [[String: Any]]
        else { throw LookupError.unreadable }
        return list.compactMap { ($0["title"] as? String).flatMap { Self.isId($0) ? $0 : nil } }
    }

    /// What Wikidata holds about these things, by id, asked in lots of fifty. A thing
    /// it does not have is left out.
    func records(of ids: [String], props: String) async throws -> [String: Record] {
        var records: [String: Record] = [:]
        var rest = ids[...]
        while !rest.isEmpty {
            try Task.checkCancellation()
            let lot = rest.prefix(Self.mostIds)
            rest = rest.dropFirst(Self.mostIds)
            let object = try await ask([
                // A name kept once for every language, as people's names are, comes as the English one.
                "action": "wbgetentities", "ids": lot.joined(separator: "|"), "props": props, "languages": "en",
                "languagefallback": "1",
            ], maxBytes: 12_000_000)
            guard let entities = object["entities"] as? [String: Any] else { throw LookupError.unreadable }
            for (id, entity) in entities {
                guard let entity = entity as? [String: Any], entity["missing"] == nil else { continue }
                records[id] = Self.record(entity)
            }
        }
        return records
    }

    /// Of these things, those that are series of books, each with its books.
    func series(amongThings things: [Thing]) async throws -> [WikidataSeries] {
        guard !things.isEmpty else { return [] }
        let ids = things.map(\.id)
        let records = try await records(of: ids, props: "claims|labels|descriptions")
        // One search finds the books that say they are in any of these. When it comes
        // back full, something of the same name has crowded the rest out (a television
        // series has hundreds of episodes): each thing is then asked about by itself.
        let saying = try await self.things(saying: ids.map { "P179=\($0)" })
        var lists = things.map { records[$0.id]?.parts.map(\.id) ?? [] }
        if saying.count >= Self.mostFound, ids.count > 1 {
            for (index, id) in ids.enumerated() {
                try Task.checkCancellation()
                lists[index] += try await self.things(saying: ["P179=\(id)"])
            }
        } else {
            lists.append(saying)
        }
        let bookIds = Self.together(lists.map { Array($0.prefix(Self.mostBooks)) }, atMost: Self.mostBooksInAll)
        guard !bookIds.isEmpty else { return [] }
        let books = try await self.records(of: bookIds, props: "claims|labels")
        var seen = Set<String>()
        let authorIds = bookIds.flatMap { books[$0]?.authors ?? [] }.filter { seen.insert($0).inserted }
        let authors = try await self.records(of: authorIds, props: "labels").compactMapValues(\.label)
        return Self.series(things: things, records: records, bookIds: bookIds, books: books, authors: authors)
    }

    // MARK: Reading the answer

    /// "Q42" from "http://www.wikidata.org/entity/Q42"; nil for anything else.
    static func id(_ address: String?) -> String? {
        guard let last = address?.split(separator: "/").last.map(String.init), isId(last) else { return nil }
        return last
    }

    public static func isId(_ text: String) -> Bool {
        text.count > 1 && text.count < 14 && text.first == "Q" && text.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Several lists of ids as one, each id once, taking from each list in turn so that
    /// a long one does not keep a short one out when there are more than `limit`.
    static func together(_ lists: [[String]], atMost limit: Int) -> [String] {
        var seen = Set<String>()
        var all: [String] = []
        for place in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where place < list.count && all.count < limit && seen.insert(list[place]).inserted {
                all.append(list[place])
            }
        }
        return all
    }

    /// One thing of an answer, read as far as a series needs it.
    static func record(_ entity: [String: Any]) -> Record {
        func english(_ field: String) -> String? {
            let text = ((entity[field] as? [String: Any])?["en"] as? [String: Any])?["value"] as? String
            return text?.trimmingCharacters(in: .whitespacesAndNewlines).nonBlank
        }
        /// The statements of one kind that are not withdrawn, each as its value and qualifiers.
        func statements(_ property: String) -> [(value: Any, qualifiers: [String: Any])] {
            let all = (entity["claims"] as? [String: Any])?[property] as? [[String: Any]] ?? []
            return all.compactMap { statement in
                guard statement["rank"] as? String != "deprecated",
                      let value = ((statement["mainsnak"] as? [String: Any])?["datavalue"] as? [String: Any])?["value"]
                else { return nil }
                return (value, statement["qualifiers"] as? [String: Any] ?? [:])
            }
        }
        func links(_ property: String) -> [Link] {
            statements(property).compactMap { statement in
                guard let id = (statement.value as? [String: Any])?["id"] as? String, isId(id) else { return nil }
                let places = statement.qualifiers["P1545"] as? [[String: Any]] ?? []
                let place = places.lazy.compactMap { ($0["datavalue"] as? [String: Any])?["value"] as? String }
                    .compactMap { $0.trimmingCharacters(in: .whitespaces).nonBlank }.first
                return Link(id: id, ordinal: place)
            }
        }
        return Record(
            label: english("labels"), about: english("descriptions"), parts: links("P527"), series: links("P179"),
            authors: links("P50").map(\.id),
            dates: statements("P577").compactMap { ($0.value as? [String: Any])?["time"] as? String }.compactMap(date))
    }

    /// A time as Wikidata writes it, "+2011-05-00T00:00:00Z", as a day: a month or a
    /// day it does not know is the first. Nil for anything else, a year before 1 included.
    static func date(_ time: String) -> Date? {
        guard time.hasPrefix("+") else { return nil }
        let parts = time.dropFirst().prefix { $0 != "T" }.split(separator: "-").map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2], year > 0 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return calendar.date(from: DateComponents(year: year, month: max(month, 1), day: max(day, 1)))
    }

    /// The things that are series of books, in the order they were given, each with the
    /// books it says it holds and those that say they are in it. A book's place is the
    /// one the series gives it; failing that the one the book gives itself.
    static func series(
        things: [Thing], records: [String: Record], bookIds: [String], books: [String: Record], authors: [String: String]
    ) -> [WikidataSeries] {
        things.compactMap { thing in
            var places: [String: String?] = [:]
            var order: [String] = []
            for part in records[thing.id]?.parts ?? [] where places[part.id] == nil {
                places[part.id] = .some(part.ordinal)
                order.append(part.id)
            }
            for id in bookIds {
                guard let said = books[id]?.series.first(where: { $0.id == thing.id }) else { continue }
                if let known = places[id] {
                    if known == nil { places[id] = .some(said.ordinal) }
                } else {
                    places[id] = .some(said.ordinal)
                    order.append(id)
                }
            }
            let list = order.compactMap { id -> WikidataSeriesBook? in
                // A book with no name in English is left out.
                guard let book = books[id], let title = book.label else { return nil }
                return WikidataSeriesBook(
                    id: id, title: title, number: places[id] ?? nil, authors: book.authors.compactMap { authors[$0] },
                    firstDate: book.dates.min())
            }
            // Something written has an author, named or not: a season of television has none.
            guard list.count >= 2, list.contains(where: { books[$0.id]?.authors.isEmpty == false }) else { return nil }
            let record = records[thing.id]
            return WikidataSeries(
                id: thing.id, title: thing.label == thing.id ? record?.label ?? thing.id : thing.label,
                about: thing.about ?? record?.about, books: inOrder(list))
        }
    }

    /// By number; those with none after, the earliest published first, and those with
    /// no date last, by title.
    static func inOrder(_ books: [WikidataSeriesBook]) -> [WikidataSeriesBook] {
        func place(_ book: WikidataSeriesBook) -> Double { book.number.flatMap(Double.init) ?? .greatestFiniteMagnitude }
        func day(_ book: WikidataSeriesBook) -> Date { book.firstDate ?? .distantFuture }
        return books.sorted { a, b in
            if place(a) != place(b) { return place(a) < place(b) }
            if a.number == nil, b.number == nil, day(a) != day(b) { return day(a) < day(b) }
            return a.title < b.title
        }
    }

    /// Those with a book by `author` first, then those with the most books.
    static func ranked(_ series: [WikidataSeries], author: String?) -> [WikidataSeries] {
        let wanted = author.map(key) ?? ""
        func isBy(_ one: WikidataSeries) -> Bool {
            !wanted.isEmpty && one.books.contains { $0.authors.contains { key($0) == wanted } }
        }
        return series.enumerated().sorted { a, b in
            let (first, second) = (isBy(a.element), isBy(b.element))
            if first != second { return first }
            if a.element.books.count != b.element.books.count { return a.element.books.count > b.element.books.count }
            return a.offset < b.offset
        }.map(\.element)
    }

    public static func key(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
            .filter { $0.isLetter || $0.isNumber }
    }
}

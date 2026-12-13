import Foundation

/// A small Wikidata, for tests: the things it knows, answered as `www.wikidata.org/w/api.php`
/// answers a search by name, a request for things by id, and a search for the things
/// that make a statement. Nothing reaches the network.
public struct FakeWikidata: Sendable {
    /// A statement that one thing is part of, or has as a part, another.
    public struct Link: Sendable {
        public var to: String
        /// The place the statement gives (`P1545`).
        public var ordinal: String?

        public init(_ to: String, _ ordinal: String? = nil) {
            self.to = to
            self.ordinal = ordinal
        }
    }

    public struct Thing: Sendable {
        /// Its name; nil for a thing with none.
        public var label: String?
        /// The language the name is written under: "en", or "mul" for a name kept once
        /// for every language, which an answer gives only when asked to fall back to it.
        public var labelLanguage = "en"
        public var about: String?
        /// What it says it has as parts (`P527`).
        public var parts: [Link]
        /// The series it says it is part of (`P179`).
        public var series: [Link]
        /// The ids of its authors (`P50`).
        public var authors: [String]
        /// When it was published (`P577`), as Wikidata writes a time: "+2011-05-00T00:00:00Z".
        public var dates: [String]

        public init(
            label: String?, about: String? = nil, parts: [Link] = [], series: [Link] = [], authors: [String] = [],
            dates: [String] = []
        ) {
            self.label = label
            self.about = about
            self.parts = parts
            self.series = series
            self.authors = authors
            self.dates = dates
        }
    }

    /// The answer to any search by name, as JSON: `{"search":[{"id":…,"label":…,"description":…}]}`.
    public var search: String
    public var things: [String: Thing]

    public init(search: String = #"{"search":[]}"#, things: [String: Thing] = [:]) {
        self.search = search
        self.things = things
    }

    /// A Wikidata that knows the things a search finds, and the books these rows say are
    /// in a series. A row is `{"s":{"value":…/Q200},"book":{"value":…/Q201},"bookLabel":{"value":…},
    /// "ordinal":{"value":…},"authorLabel":{"value":…}}`, one for each author of a book;
    /// the rows are the `bindings` of `{"results":{"bindings":[…]}}`. A book whose label
    /// is its own id has no name in English. Each book says itself which series it is in.
    public init(search: String, bookRows: String) {
        self.init(search: search)
        func value(_ field: Any?) -> String? { (field as? [String: Any])?["value"] as? String }
        func id(_ address: String?) -> String? { address?.split(separator: "/").last.map(String.init) }
        if let object = try? JSONSerialization.jsonObject(with: Data(search.utf8)) as? [String: Any] {
            for item in object["search"] as? [[String: Any]] ?? [] {
                guard let id = item["id"] as? String else { continue }
                things[id] = Thing(label: item["label"] as? String, about: item["description"] as? String)
            }
        }
        let object = try? JSONSerialization.jsonObject(with: Data(bookRows.utf8)) as? [String: Any]
        let rows = (object?["results"] as? [String: Any])?["bindings"] as? [[String: Any]] ?? []
        var authorIds: [String: String] = [:]
        for row in rows {
            guard let series = id(value(row["s"])), let book = id(value(row["book"])) else { continue }
            let label = value(row["bookLabel"])
            var thing = things[book] ?? Thing(label: label == book ? nil : label)
            if !thing.series.contains(where: { $0.to == series }) {
                thing.series.append(Link(series, value(row["ordinal"])))
            }
            if let author = value(row["authorLabel"]) {
                let authorId = authorIds[author] ?? "Q\(900_000 + authorIds.count)"
                authorIds[author] = authorId
                things[authorId] = Thing(label: author)
                if !thing.authors.contains(authorId) { thing.authors.append(authorId) }
            }
            things[book] = thing
            if things[series] == nil { things[series] = Thing(label: nil) }
        }
    }

    /// The answer to a request, and its status: 200 for all but a request it does not know.
    public func answer(_ url: URL) -> (data: Data, status: Int) {
        var query: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] { query[item.name] = item.value }
        switch query["action"] {
        case "wbsearchentities":
            return (Data(search.utf8), 200)
        case "wbgetentities":
            var entities: [String: Any] = [:]
            for id in (query["ids"] ?? "").split(separator: "|").map(String.init) {
                entities[id] = things[id].map {
                    entity(id, $0, props: query["props"] ?? "", fallsBack: query["languagefallback"] != nil)
                } ?? ["id": id, "missing": ""]
            }
            return (json(["entities": entities, "success": 1]), 200)
        case "query":
            // "haswbstatement:P179=Q1|P179=Q2": the things that make any of these statements.
            let wanted = (query["srsearch"] ?? "").replacingOccurrences(of: "haswbstatement:", with: "")
                .split(separator: "|").map { $0.split(separator: "=").map(String.init) }
            let found = things.filter { _, thing in
                wanted.contains { clause in
                    guard clause.count == 2 else { return false }
                    let links = clause[0] == "P179" ? thing.series : clause[0] == "P527" ? thing.parts : []
                    return links.contains { $0.to == clause[1] }
                }
            }
            let limit = Int(query["srlimit"] ?? "") ?? 10
            let titles = found.keys.sorted { ($0.count, $0) < ($1.count, $1) }.prefix(limit).map { ["ns": 0, "title": $0] as [String: Any] }
            return (json(["query": ["search": titles]]), 200)
        default:
            return (Data("{}".utf8), 400)
        }
    }

    private func json(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }

    private func entity(_ id: String, _ thing: Thing, props: String, fallsBack: Bool) -> [String: Any] {
        var entity: [String: Any] = ["id": id, "type": "item"]
        if props.contains("labels"), let label = thing.label {
            if thing.labelLanguage == "en" {
                entity["labels"] = ["en": ["language": "en", "value": label]]
            } else if fallsBack {
                entity["labels"] = ["en": ["language": thing.labelLanguage, "value": label, "for-language": "en"]]
            }
        }
        if props.contains("descriptions"), let about = thing.about {
            entity["descriptions"] = ["en": ["language": "en", "value": about]]
        }
        guard props.contains("claims") else { return entity }
        func item(_ to: String) -> [String: Any] {
            ["snaktype": "value", "datavalue": ["type": "wikibase-entityid", "value": ["entity-type": "item", "id": to]]]
        }
        func statement(_ link: Link) -> [String: Any] {
            var statement: [String: Any] = ["mainsnak": item(link.to), "rank": "normal"]
            if let ordinal = link.ordinal {
                statement["qualifiers"] = ["P1545": [["snaktype": "value", "datavalue": ["type": "string", "value": ordinal]]]]
            }
            return statement
        }
        var claims: [String: Any] = [:]
        if !thing.parts.isEmpty { claims["P527"] = thing.parts.map(statement) }
        if !thing.series.isEmpty { claims["P179"] = thing.series.map(statement) }
        if !thing.authors.isEmpty { claims["P50"] = thing.authors.map { ["mainsnak": item($0), "rank": "normal"] } }
        if !thing.dates.isEmpty {
            claims["P577"] = thing.dates.map { time in
                ["mainsnak": ["snaktype": "value", "datavalue": ["type": "time", "value": ["time": time, "precision": 11]]], "rank": "normal"]
            }
        }
        entity["claims"] = claims
        return entity
    }
}

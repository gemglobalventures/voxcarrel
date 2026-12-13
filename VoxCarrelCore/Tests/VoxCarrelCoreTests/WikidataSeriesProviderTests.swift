import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// WD1–WD5: what Wikidata says a series holds.
@Suite struct WikidataSeriesProviderTests {
    static let search = """
        {"search":[
          {"id":"Q100","label":"Tidewater","description":"television series"},
          {"id":"Q200","label":"Tidewater","description":"series of novels by Ines Calloway"},
          {"id":"notanid","label":"Junk"}
        ]}
        """

    private static func row(_ series: String, _ book: String, _ label: String, _ ordinal: String?, _ author: String?) -> String {
        var fields = [
            "\"s\":{\"value\":\"http://www.wikidata.org/entity/\(series)\"}",
            "\"book\":{\"value\":\"http://www.wikidata.org/entity/\(book)\"}",
            "\"bookLabel\":{\"value\":\"\(label)\"}",
        ]
        if let ordinal { fields.append("\"ordinal\":{\"value\":\"\(ordinal)\"}") }
        if let author { fields.append("\"authorLabel\":{\"value\":\"\(author)\"}") }
        return "{" + fields.joined(separator: ",") + "}"
    }

    static let books = "{\"results\":{\"bindings\":[" + [
        // The television series: its seasons have no author.
        row("Q100", "Q101", "Season 1", "1", nil), row("Q100", "Q102", "Season 2", "2", nil),
        // The novels, out of order, one row for each author of a book, one with no number,
        // one with no name in English.
        row("Q200", "Q203", "Harbour of Glass", "3", "Ines Calloway"),
        row("Q200", "Q201", "Salt Road", "1", "Ines Calloway"),
        row("Q200", "Q201", "Salt Road", "1", "Second Writer"),
        row("Q200", "Q202", "The Drowned Bell", "2", "Ines Calloway"),
        row("Q200", "Q204", "Low Water", "2.5", "Ines Calloway"),
        row("Q200", "Q205", "A Tidewater Companion", nil, "Ines Calloway"),
        row("Q200", "Q206", "Q206", "9", "Ines Calloway"),
    ].joined(separator: ",") + "]}}"

    private func provider(_ http: FakeHTTP) -> WikidataSeriesProvider { WikidataSeriesProvider(http: http) }

    private func http() -> FakeHTTP { Self.http(FakeWikidata(search: Self.search, bookRows: Self.books)) }

    private static func http(_ wikidata: FakeWikidata) -> FakeHTTP {
        FakeHTTP { url in wikidata.answer(url) }
    }

    private static func found(_ ids: String...) -> String {
        "{\"search\":[" + ids.map { "{\"id\":\"\($0)\",\"label\":\"Tidewater\"}" }.joined(separator: ",") + "]}"
    }

    private static func value(_ name: String, of request: FakeHTTP.Request) -> String? {
        URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    private typealias Thing = FakeWikidata.Thing
    private typealias Link = FakeWikidata.Link
    private static let writer: [String: Thing] = ["Q9": Thing(label: "Ines Calloway")]

    // WD1: a series is found by its name, with its books in order; what shares the
    // name and is not written is left out.
    @Test func WD1_aSeriesIsFoundByNameWithItsBooksInOrder() async throws {
        let http = http()
        let found = try await provider(http).series(named: " Tidewater ", author: "Ines Calloway")
        #expect(found.map(\.id) == ["Q200"])
        let series = try #require(found.first)
        #expect(series.title == "Tidewater" && series.about == "series of novels by Ines Calloway")
        #expect(series.page?.absoluteString == "https://www.wikidata.org/wiki/Q200")
        #expect(series.books.map(\.title) == ["Salt Road", "The Drowned Bell", "Low Water", "Harbour of Glass", "A Tidewater Companion"])
        #expect(series.books.map(\.number) == ["1", "2", "2.5", "3", nil])
        #expect(series.books[0].authors == ["Ines Calloway", "Second Writer"] && series.books[0].id == "Q201")
    }

    // WD2: every request is to Wikidata's ordinary interface, over https, saying who
    // asks: the things by the name, those things themselves, the books that say they
    // are in one of them, the books, and their authors. Nothing is asked about what
    // is no id.
    @Test func WD2_whatIsAskedOfWikidata() async throws {
        let http = http()
        _ = try await provider(http).series(named: "Tidewater")
        #expect(http.requests.count == 5)
        for request in http.requests {
            let parts = try #require(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
            #expect(parts.scheme == "https" && parts.host == "www.wikidata.org" && parts.path == "/w/api.php")
            #expect(Self.value("format", of: request) == "json")
            #expect(request.headers["User-Agent"]?.hasPrefix("VoxCarrel/") == true)
            #expect(request.url.absoluteString.contains("notanid") == false)
        }
        #expect(http.requests.map { Self.value("action", of: $0) } == [
            "wbsearchentities", "wbgetentities", "query", "wbgetentities", "wbgetentities",
        ])
        #expect(Self.value("search", of: http.requests[0]) == "Tidewater")
        #expect(Self.value("ids", of: http.requests[1]) == "Q100|Q200")
        #expect(Self.value("props", of: http.requests[1]) == "claims|labels|descriptions")
        #expect(Self.value("languages", of: http.requests[1]) == "en")
        #expect(Self.value("list", of: http.requests[2]) == "search")
        #expect(Self.value("srsearch", of: http.requests[2]) == "haswbstatement:P179=Q100|P179=Q200")
        #expect(Self.value("srlimit", of: http.requests[2]) == "500")
        #expect(Self.value("ids", of: http.requests[3])?.split(separator: "|").count == 8)
    }

    @Test func WD_theQueryServiceIsNeverAsked() async throws {
        let http = http()
        _ = try await provider(http).series(named: "Tidewater")
        _ = try await provider(http).series(ofBookTitled: "Salt Road")
        #expect(!http.requests.isEmpty && http.requests.allSatisfy { $0.url.host == "www.wikidata.org" })
    }

    @Test func WD_numbersFromTheSeriesRecord() async throws {
        var things = Self.writer
        things["Q200"] = Thing(label: "Tidewater", parts: [Link("Q202", "2"), Link("Q201", "1"), Link("Q203", "3")])
        for (id, title) in [("Q201", "Salt Road"), ("Q202", "The Drowned Bell"), ("Q203", "Harbour of Glass")] {
            things[id] = Thing(label: title, authors: ["Q9"])
        }
        let found = try await provider(Self.http(FakeWikidata(search: Self.found("Q200"), things: things))).series(named: "Tidewater")
        let series = try #require(found.first)
        #expect(series.books.map(\.title) == ["Salt Road", "The Drowned Bell", "Harbour of Glass"])
        #expect(series.books.map(\.number) == ["1", "2", "3"] && series.books[0].authors == ["Ines Calloway"])
    }

    // The series lists its parts without places; each book says its own.
    @Test func WD_numbersFromTheBooks() async throws {
        var things = Self.writer
        things["Q200"] = Thing(label: "Tidewater", parts: [Link("Q201"), Link("Q202")])
        things["Q201"] = Thing(label: "Salt Road", series: [Link("Q200", "1")], authors: ["Q9"])
        things["Q202"] = Thing(label: "The Drowned Bell", series: [Link("Q200", " 2 ")], authors: ["Q9"])
        // In the series by its own word alone, and in another series besides.
        things["Q203"] = Thing(label: "Harbour of Glass", series: [Link("Q777", "9"), Link("Q200", "3")], authors: ["Q9"])
        let found = try await provider(Self.http(FakeWikidata(search: Self.found("Q200"), things: things))).series(named: "Tidewater")
        #expect(found.first?.books.map(\.id) == ["Q201", "Q202", "Q203"])
        #expect(found.first?.books.map(\.number) == ["1", "2", "3"])
    }

    @Test func WD_aBookFoundBothWaysIsOnce() async throws {
        var things = Self.writer
        things["Q200"] = Thing(label: "Tidewater", parts: [Link("Q201", "1"), Link("Q202", "2")])
        // The series' own place for a book comes before the book's.
        things["Q201"] = Thing(label: "Salt Road", series: [Link("Q200", "7")], authors: ["Q9"])
        things["Q202"] = Thing(label: "The Drowned Bell", series: [Link("Q200")], authors: ["Q9"])
        let found = try await provider(Self.http(FakeWikidata(search: Self.found("Q200"), things: things))).series(named: "Tidewater")
        #expect(found.first?.books.map(\.id) == ["Q201", "Q202"] && found.first?.books.map(\.number) == ["1", "2"])
    }

    @Test func WD_firstDateIsTheEarliest() async throws {
        var things = Self.writer
        things["Q200"] = Thing(label: "Tidewater")
        things["Q201"] = Thing(
            label: "Salt Road", series: [Link("Q200", "1")], authors: ["Q9"],
            dates: ["+2014-03-09T00:00:00Z", "+2011-05-00T00:00:00Z", "+2012-00-00T00:00:00Z"])
        things["Q202"] = Thing(label: "The Drowned Bell", series: [Link("Q200", "2")], authors: ["Q9"])
        let found = try await provider(Self.http(FakeWikidata(search: Self.found("Q200"), things: things))).series(named: "Tidewater")
        let books = try #require(found.first?.books)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        // A date known to the month is the month's first day.
        #expect(books[0].firstDate == calendar.date(from: DateComponents(year: 2011, month: 5, day: 1)))
        #expect(books[1].firstDate == nil)
    }

    @Test func WD_unnumberedGoByDateThenTitleAfterTheNumbered() async throws {
        var things = Self.writer
        things["Q200"] = Thing(label: "Tidewater")
        func book(_ title: String, _ number: String?, _ date: String?) -> Thing {
            Thing(label: title, series: [Link("Q200", number)], authors: ["Q9"], dates: date.map { ["+\($0)-00-00T00:00:00Z"] } ?? [])
        }
        things["Q201"] = book("Zeta", nil, nil)
        things["Q202"] = book("Later", nil, "2015")
        things["Q203"] = book("Second", "2", "1999")
        things["Q204"] = book("Alpha", nil, nil)
        things["Q205"] = book("Earlier", nil, "2011")
        things["Q206"] = book("First", "1", "2020")
        let found = try await provider(Self.http(FakeWikidata(search: Self.found("Q200"), things: things))).series(named: "Tidewater")
        #expect(found.first?.books.map(\.title) == ["First", "Second", "Earlier", "Later", "Alpha", "Zeta"])
    }

    @Test func WD_moreThanFiftyBooksAreAskedInBatches() async throws {
        var things = Self.writer
        things["Q200"] = Thing(label: "Tidewater")
        for index in 1...64 {
            things["Q\(1000 + index)"] = Thing(label: "Book \(index)", series: [Link("Q200", "\(index)")], authors: ["Q9"])
        }
        let http = Self.http(FakeWikidata(search: Self.found("Q200"), things: things))
        let found = try await provider(http).series(named: "Tidewater")
        #expect(found.first?.books.count == 64 && found.first?.books.last?.number == "64")
        let asked = http.requests.filter { Self.value("action", of: $0) == "wbgetentities" }.compactMap { Self.value("ids", of: $0) }
        // The series, the books in two lots, and their one author.
        #expect(asked.map { $0.split(separator: "|").count } == [1, 50, 14, 1])
    }

    // Wikidata keeps many names, people's above all, once for every language and not
    // under English: they are read all the same. An author with no name at all still
    // makes a book something written.
    @Test func WD_aNameKeptForEveryLanguageIsRead() async throws {
        var things: [String: Thing] = [:]
        var writer = Thing(label: "Ines Calloway")
        writer.labelLanguage = "mul"
        things["Q9"] = writer
        things["Q8"] = Thing(label: nil)
        things["Q200"] = Thing(label: "Tidewater")
        var salt = Thing(label: "Salt Road", series: [Link("Q200", "1")], authors: ["Q9"])
        salt.labelLanguage = "mul"
        things["Q201"] = salt
        things["Q202"] = Thing(label: "The Drowned Bell", series: [Link("Q200", "2")], authors: ["Q8"])
        things["Q300"] = Thing(label: "Tidewater")
        things["Q301"] = Thing(label: "Low Water", series: [Link("Q300", "1")], authors: ["Q8"])
        things["Q302"] = Thing(label: "Spring Tide", series: [Link("Q300", "2")], authors: ["Q8"])
        let found = try await provider(Self.http(FakeWikidata(search: Self.found("Q200", "Q300"), things: things))).series(named: "Tidewater")
        #expect(found.map(\.id) == ["Q200", "Q300"])
        #expect(found.first?.books.map(\.title) == ["Salt Road", "The Drowned Bell"])
        #expect(found.first?.books.map(\.authors) == [["Ines Calloway"], []])
    }

    // A television series of the same name, with hundreds of episodes that say they are
    // part of it, does not crowd the books out of what is looked into.
    @Test func WD_aLargeNamesakeDoesNotCutTheSeriesShort() async throws {
        var things = Self.writer
        things["Q100"] = Thing(label: "Tidewater", about: "television series")
        for index in 1...520 { things["Q\(1000 + index)"] = Thing(label: "Episode \(index)", series: [Link("Q100", "\(index)")]) }
        things["Q200"] = Thing(label: "Tidewater", about: "series of novels")
        for (index, title) in ["Salt Road", "The Drowned Bell", "Harbour of Glass"].enumerated() {
            things["Q\(90_001 + index)"] = Thing(label: title, series: [Link("Q200", "\(index + 1)")], authors: ["Q9"])
        }
        let http = Self.http(FakeWikidata(search: Self.found("Q100", "Q200"), things: things))
        let found = try await provider(http).series(named: "Tidewater")
        #expect(found.map(\.id) == ["Q200"])
        #expect(found.first?.books.map(\.title) == ["Salt Road", "The Drowned Bell", "Harbour of Glass"])
        // The one search came back full, so each thing was asked about by itself.
        let searches = http.requests.compactMap { Self.value("srsearch", of: $0) }
        #expect(searches == ["haswbstatement:P179=Q100|P179=Q200", "haswbstatement:P179=Q100", "haswbstatement:P179=Q200"])
    }

    // A book's series is found from the book: the one it says it is in, and the one
    // that says it holds it.
    @Test func WD_aSeriesIsFoundFromOneOfItsBooks() async throws {
        var things = Self.writer
        things["Q200"] = Thing(label: "Tidewater Chronicles", about: "series of novels", parts: [Link("Q201", "1"), Link("Q202", "2")])
        things["Q201"] = Thing(label: "Salt Road", authors: ["Q9"])
        things["Q202"] = Thing(label: "The Drowned Bell", series: [Link("Q200")], authors: ["Q9"])
        let said = try await provider(Self.http(FakeWikidata(search: Self.found("Q202"), things: things))).series(ofBookTitled: "The Drowned Bell")
        #expect(said.map(\.id) == ["Q200"] && said.first?.title == "Tidewater Chronicles" && said.first?.about == "series of novels")
        let held = try await provider(Self.http(FakeWikidata(search: Self.found("Q201"), things: things))).series(ofBookTitled: "Salt Road")
        #expect(held.map(\.id) == ["Q200"] && held.first?.books.map(\.number) == ["1", "2"])
        let none = FakeHTTP(data: Data("{\"search\":[]}".utf8))
        #expect(try await provider(none).series(ofBookTitled: "No Such Book").isEmpty && none.requests.count == 1)
    }

    // WD3: a name nothing goes by asks once and finds nothing; a blank name asks nothing.
    @Test func WD3_nothingByThatName() async throws {
        let none = FakeHTTP(data: Data("{\"search\":[]}".utf8))
        #expect(try await provider(none).series(named: "No Such Series").isEmpty)
        #expect(none.requests.count == 1)
        let blank = FakeHTTP(data: Data("{}".utf8))
        #expect(try await provider(blank).series(named: "   ").isEmpty && blank.requests.isEmpty)
    }

    // WD4: an answer that cannot be read, and one that is refused, are said as such.
    @Test func WD4_whatGoesWrongIsSaid() async throws {
        await #expect(throws: LookupError.unreadable) { _ = try await provider(FakeHTTP(data: Data("<html>".utf8))).series(named: "X") }
        // A refusal is thrown, and nothing more is asked.
        let refused = FakeHTTP(data: Data(), status: 429)
        await #expect(throws: LookupError.refused(status: 429)) { _ = try await provider(refused).series(named: "X") }
        #expect(refused.requests.count == 1)
        let half = FakeHTTP { url in
            url.absoluteString.contains("wbsearchentities") ? (Data(Self.search.utf8), 200) : (Data("busy".utf8), 503)
        }
        await #expect(throws: LookupError.refused(status: 503)) { _ = try await provider(half).series(named: "Tidewater") }
        #expect(half.requests.count == 2)
        let odd = FakeHTTP { url in
            url.absoluteString.contains("wbsearchentities") ? (Data(Self.search.utf8), 200) : (Data("{\"error\":{}}".utf8), 200)
        }
        await #expect(throws: LookupError.unreadable) { _ = try await provider(odd).series(named: "Tidewater") }
    }

    // WD5: of several series by one name, the one with a book by the author asked
    // about comes first, then the one with the most books; ids are told from addresses.
    @Test func WD5_whichSeriesComesFirst() throws {
        func series(_ id: String, _ author: String, _ count: Int) -> WikidataSeries {
            WikidataSeries(id: id, title: "Same Name", about: nil, books: (1...count).map {
                WikidataSeriesBook(id: "\(id)\($0)", title: "Book \($0)", number: "\($0)", authors: [author])
            })
        }
        let all = [series("Q1", "Someone Else", 9), series("Q2", "Inès Calloway", 3), series("Q3", "Another", 12)]
        #expect(WikidataSeriesProvider.ranked(all, author: "ines calloway").map(\.id) == ["Q2", "Q3", "Q1"])
        #expect(WikidataSeriesProvider.ranked(all, author: nil).map(\.id) == ["Q3", "Q1", "Q2"])
        #expect(WikidataSeriesProvider.id("http://www.wikidata.org/entity/Q42") == "Q42")
        #expect(WikidataSeriesProvider.id("http://example.com/Q42x") == nil && !WikidataSeriesProvider.isId("Q") && !WikidataSeriesProvider.isId("P179"))
    }
}

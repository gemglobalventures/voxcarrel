import Foundation
import Testing
@testable import VoxCarrelCore

/// Metron as a source for comics. The answers here are shaped as Metron's own source
/// builds them (its serializers for a list of issues and for one issue); none is an
/// answer its service gave.
@Suite struct MetronProviderTests {
    static let list = """
        {"count": 2, "next": null, "previous": null, "results": [
          {"id": 31660, "series": {"id": 2222, "name": "Saga", "volume": 1, "year_began": 2012},
           "number": "3", "issue": "Saga (2012) #3", "cover_date": "2012-05-01", "store_date": "2012-05-16",
           "image": "https://static.metron.cloud/media/issue/2021/06/01/saga-3.jpg", "cover_hash": "", "modified": "2023-01-01T00:00:00Z"},
          {"id": 99, "series": {"id": 7, "name": "Saga of the Swamp Thing", "volume": 1, "year_began": 1982},
           "number": "3", "issue": "Saga of the Swamp Thing (1982) #3", "cover_date": "1982-07-01",
           "image": "http://elsewhere.example/x.jpg", "modified": "2023-01-01T00:00:00Z"},
          {"id": "not a number", "series": {"name": "Bad"}}
        ]}
        """

    static func issue(type: String = "Single Issue", title: String = "", stories: String = #"["Chapter Three"]"#) -> String {
        """
        {"id": 31660, "publisher": {"id": 4, "name": "Image Comics"}, "imprint": null,
         "series": {"id": 2222, "name": "Saga", "alt_names": [], "sort_name": "Saga", "volume": 1, "year_began": 2012,
                    "series_type": {"id": 1, "name": "\(type)"}, "genres": [{"id": 1, "name": "Science Fiction"}, {"id": 2, "name": "Fantasy"}],
                    "language": "en"},
         "number": "3", "alt_number": "", "title": "\(title)", "name": \(stories),
         "cover_date": "2012-05-01", "store_date": "2012-05-16", "price": "2.99", "isbn": "", "upc": "70985301033000311",
         "page": 32, "desc": "The summary.", "image": "https://static.metron.cloud/media/issue/2021/06/01/saga-3.jpg",
         "credits": [
            {"id": 1, "creator": "Fiona Staples", "role": [{"id": 2, "name": "Artist"}, {"id": 3, "name": "Cover"}]},
            {"id": 2, "creator": "Brian K. Vaughan", "role": [{"id": 1, "name": "Writer"}]},
            {"id": 3, "creator": "Brian K. Vaughan", "role": [{"id": 9, "name": "Story"}]}
         ],
         "cv_id": 1, "gcd_id": 2, "resource_url": "https://metron.cloud/issue/saga-2012-3/"}
        """
    }

    static func query(_ series: String, _ number: String?, isbn: String? = nil) -> LookupQuery {
        var metadata = BookMetadata(title: "x")
        metadata.series = series
        metadata.seriesNumber = number
        return LookupQuery(title: "x", isbn: isbn, comic: ComicQuery(metadata: metadata))
    }

    func items(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    // MT1
    @Test func aComicIsSearchedForByItsSeriesAndNumberAsTheLibraryKeepsThem() {
        var metadata = BookMetadata(title: "The Will")
        metadata.series = "Saga (2012)"
        metadata.seriesNumber = "3"
        #expect(ComicQuery(metadata: metadata) == ComicQuery(series: "Saga", number: "3", yearBegan: 2012))
        metadata.series = "Akira v2"
        metadata.seriesNumber = "v4"
        #expect(ComicQuery(metadata: metadata) == ComicQuery(series: "Akira", number: "4", volume: 2, isCollected: true))
        metadata.series = "2000 AD"
        metadata.seriesNumber = nil
        #expect(ComicQuery(metadata: metadata) == ComicQuery(series: "2000 AD"))
        // A comic of no series is searched for by its title.
        metadata.series = nil
        metadata.title = "Watchmen"
        #expect(ComicQuery(metadata: metadata) == ComicQuery(series: "Watchmen"))
        metadata.title = " "
        #expect(ComicQuery(metadata: metadata) == nil)
    }

    // MT2
    @Test func onlyTheSeriesTheNumberAndTheRunAreSentWithTheToken() async throws {
        let http = FakeHTTP(data: Data(Self.list.utf8))
        let found = try await MetronProvider(http: http, token: "tok").search(Self.query("Saga (2012)", "3"))
        let asked = try #require(http.requests.first)
        #expect(http.requests.count == 1)
        #expect(asked.url.absoluteString.hasPrefix("https://metron.cloud/api/issue/?"))
        #expect(items(asked.url) == ["series_name": "Saga", "number": "3", "series_year_began": "2012"])
        #expect(asked.headers == ["Authorization": "Bearer tok", "Accept": "application/json"])
        #expect(http.limits.first?.redirectHosts == ["metron.cloud"])

        #expect(found.map(\.id) == ["metron:31660", "metron:99"])
        let first = try #require(found.first)
        #expect(first.source == .metron && first.hasMoreDetails)
        #expect(first.metadata.series == "Saga (2012)" && first.metadata.seriesNumber == "3")
        #expect(first.metadata.title == "Saga #3" && first.metadata.year == 2012)
        #expect(first.note == "Saga (2012) #3 · 2012-05-01")
        #expect(first.coverURL?.host == "static.metron.cloud")
        // A picture that is not on Metron's own hosts, or not encrypted, is not taken.
        #expect(found[1].coverURL == nil)
        #expect(found[1].metadata.series == "Saga of the Swamp Thing (1982)")
    }

    // MT3
    @Test func aRunTheLibraryHasUnderAnotherYearIsAskedForAgainWithoutIt() async throws {
        let http = FakeHTTP { url in
            let asked = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let empty = #"{"count": 0, "results": []}"#
            return (Data((asked.contains { $0.name == "series_year_began" } ? empty : Self.list).utf8), 200)
        }
        let found = try await MetronProvider(http: http, token: "t").search(Self.query("Saga (2011)", "3"))
        #expect(http.requests.count == 2)
        #expect(items(http.requests[1].url) == ["series_name": "Saga", "number": "3"])
        #expect(found.count == 2)
        // A book is asked nothing of, and nor is a comic with nothing to ask by.
        let quiet = FakeHTTP(data: Data(Self.list.utf8))
        #expect(try await MetronProvider(http: quiet, token: "t").search(LookupQuery(title: "Dune")).isEmpty)
        #expect(quiet.requests.isEmpty)
    }

    // MT4
    @Test func oneIssueGivesItsDetails() async throws {
        let page = try JSONSerialization.jsonObject(with: Data(Self.list.utf8)) as? [String: Any]
        let first = (page?["results"] as? [[String: Any]])?.first ?? [:]
        let made = MetronProvider.candidate(fromListed: first)
        let listed = try #require(made)
        let http = FakeHTTP(data: Data(Self.issue().utf8))
        let whole = try await MetronProvider(http: http, token: "tok").details(for: listed)
        #expect(http.requests.first?.url.absoluteString == "https://metron.cloud/api/issue/31660/")
        #expect(http.requests.first?.headers["Authorization"] == "Bearer tok")
        #expect(whole.metadata.title == "Chapter Three")
        #expect(whole.metadata.series == "Saga (2012)" && whole.metadata.seriesNumber == "3")
        #expect(whole.metadata.authors == ["Brian K. Vaughan"])
        #expect(whole.metadata.publisher == "Image Comics" && whole.metadata.year == 2012)
        #expect(whole.metadata.summary == "The summary.")
        #expect(whole.metadata.genres == ["Science Fiction", "Fantasy"])
        #expect(whole.metadata.isbn == nil)
        #expect(whole.note == "Single Issue · 2012-05-01 · 32 pages")
        #expect(!whole.hasMoreDetails && whole.id == listed.id)
    }

    // MT5
    @Test func aCollectedVolumesNumberIsAVolumes() async throws {
        let listed = LookupCandidate(id: "metron:31660", source: .metron, metadata: BookMetadata(title: "Saga #3"))
        let collected = try await MetronProvider(
            http: FakeHTTP(data: Data(Self.issue(type: "Trade Paperback", title: "Volume Three", stories: "[]").utf8)), token: "t"
        ).details(for: listed)
        #expect(collected.metadata.seriesNumber == "v3" && collected.metadata.title == "Volume Three")
        #expect(PathBuilder.comicFileStem(metadata: collected.metadata) == "Saga (2012) v03")
        // With no title of its own, it is named for its series and volume.
        let untitled = try await MetronProvider(
            http: FakeHTTP(data: Data(Self.issue(type: "Hardcover", stories: "[]").utf8)), token: "t"
        ).details(for: listed)
        #expect(untitled.metadata.title == "Saga Vol. 3")
    }

    // MT6
    @Test func aTokenThatIsRefusedAndAnAnswerThatIsNoAnswerAreSaid() async {
        await #expect(throws: LookupError.refused(status: 401)) {
            _ = try await MetronProvider(http: FakeHTTP(data: Data("{}".utf8), status: 401), token: "t")
                .search(Self.query("Saga", "3"))
        }
        await #expect(throws: LookupError.unreadable) {
            _ = try await MetronProvider(http: FakeHTTP(data: Data("<html>".utf8)), token: "t").search(Self.query("Saga", "3"))
        }
        await #expect(throws: LookupError.refused(status: 429)) {
            _ = try await MetronProvider(http: FakeHTTP(data: Data(), status: 429), token: "t")
                .details(for: LookupCandidate(id: "metron:5", source: .metron, metadata: BookMetadata()))
        }
    }

    // MT7
    @Test func comicsAreAskedOfMetronAndBooksOfTheOthers() async {
        let http = FakeHTTP { url in
            (Data((url.host == "metron.cloud" ? Self.list : #"{"docs": []}"#).utf8), 200)
        }
        let both = LookupConfiguration(sources: [.openLibrary, .metron], audibleStores: [], metronToken: "tok")
        let service = LookupService.standard(both, http: http)
        #expect(service.sources == [.openLibrary, .metron])

        let comic = await service.search(Self.query("Saga (2012)", "3"), preferAudio: false, language: nil)
        #expect(comic.searched == [.metron])
        #expect(Set(http.urls.compactMap(\.host)) == ["metron.cloud"])

        let book = await service.search(LookupQuery(title: "Dune", author: "Frank Herbert"), preferAudio: false, language: nil)
        #expect(book.searched == [.openLibrary])

        // A comic with an ISBN is a book to the sources that know books.
        let volume = await service.search(Self.query("Saga (2012)", "v1", isbn: "9781607066019"), preferAudio: false, language: nil)
        #expect(volume.searched == [.openLibrary, .metron])

        // With no token, Metron is not there to ask, on or not.
        let none = LookupService.standard(LookupConfiguration(sources: [.metron], audibleStores: []), http: http)
        #expect(none.sources.isEmpty)
        #expect(LookupService.coverHosts.contains("static.metron.cloud"))
    }

    // MT9: seen for real on 2026-12-01. Asked for "Saga" #1, Metron listed 34 issues in
    // the order of their series' names, Saga itself 23rd and 24th: past the length kept.
    @Test func theSeriesOfThatVeryNameComeFirstHoweverManyOthersHaveTheWordInTheirs() async throws {
        func listed(_ id: Int, _ name: String, _ year: Int) -> String {
            #"{"id": \#(id), "series": {"id": \#(id), "name": "\#(name)", "volume": 1, "year_began": \#(year)}, "number": "1", "issue": "\#(name) (\#(year)) #1", "cover_date": "\#(year)-03-01"}"#
        }
        let others = (1...20).map { listed($0, "Annihilation Saga \($0)", 2007) }
        let all = others + [listed(500, "Saga", 2012), listed(501, "saga ", 2024), listed(600, "Saga of the Swamp Thing", 1982)]
        let http = FakeHTTP(data: Data(#"{"count": 23, "results": [\#(all.joined(separator: ","))]}"#.utf8))
        let found = try await MetronProvider(http: http, token: "t", limit: 12).search(Self.query("Saga", "1"))
        #expect(found.count == 12)
        #expect(found.prefix(2).map(\.id) == ["metron:500", "metron:501"])
        // The rest stay in Metron's own order.
        #expect(found.dropFirst(2).map(\.id) == (1...10).map { "metron:\($0)" })
    }

    // MT10: seen for real on 2026-12-01. Metron lists a comic's single issues and its
    // trades as series of one name; only what it calls each issue tells them apart.
    @Test func aVolumesLookupOffersTheTradeFirstAndAnIssuesTheIssue() async throws {
        let list = """
            {"count": 4, "results": [
              {"id": 1, "series": {"id": 9, "name": "Doug Wildey's Rio: The Complete Saga", "volume": 1, "year_began": 2012}, "number": "1", "issue": "Doug Wildey's Rio: The Complete Saga HC (2012) #1", "cover_date": "2012-06-01"},
              {"id": 7997, "series": {"id": 916, "name": "Saga", "volume": 1, "year_began": 2012}, "number": "1", "issue": "Saga (2012) #1", "cover_date": "2012-03-01"},
              {"id": 52773, "series": {"id": 3892, "name": "Saga", "volume": 1, "year_began": 2012}, "number": "1", "issue": "Saga TPB (2012) #1", "cover_date": "2012-10-01"},
              {"id": 4, "series": {"id": 5, "name": "Trade Wars", "volume": 1, "year_began": 2012}, "number": "1", "issue": "Trade Wars (2012) #1", "cover_date": "2012-01-01"}
            ]}
            """
        let http = FakeHTTP(data: Data(list.utf8))
        let volume = try await MetronProvider(http: http, token: "t").search(Self.query("Saga (2012)", "v1"))
        #expect(volume.map(\.id) == ["metron:52773", "metron:7997", "metron:1", "metron:4"])
        let issue = try await MetronProvider(http: http, token: "t").search(Self.query("Saga (2012)", "1"))
        #expect(issue.map(\.id) == ["metron:7997", "metron:52773", "metron:4", "metron:1"])
        // A series whose own name has such a word in it is not taken for a collected one.
        let items = try #require((try JSONSerialization.jsonObject(with: Data(list.utf8)) as? [String: Any])?["results"] as? [[String: Any]])
        #expect(items.map(MetronProvider.saysCollected) == [true, false, true, false])
    }
}

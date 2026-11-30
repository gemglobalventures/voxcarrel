import Foundation
import Testing
@testable import VoxCarrelCore

/// The Grand Comics Database as a source for comics. The answers here have the shape
/// of ones its service gave on 2026-11-30, cut down.
@Suite struct GCDProviderTests {
    static let list = """
        {"count": 4, "next": null, "previous": null, "results": [
          {"api_url": "https://www.comics.org/api/issue/976698/", "series_name": "DC Saga (2012 series)", "descriptor": "3",
           "publication_date": "juillet 2012", "price": "5.60 EUR", "page_count": "100.000", "variant_of": null,
           "series": "https://www.comics.org/api/series/65817/"},
          {"api_url": "https://www.comics.org/api/issue/944800/", "series_name": "Saga (2012 series)", "descriptor": "3",
           "publication_date": "May 2012", "price": "2.99 USD", "page_count": "32.000", "variant_of": null,
           "series": "https://www.comics.org/api/series/63051/"},
          {"api_url": "https://www.comics.org/api/issue/944801/", "series_name": "Saga (2012 series)", "descriptor": "3",
           "publication_date": "May 2012", "price": "2.99 USD", "page_count": "32.000",
           "variant_of": "https://www.comics.org/api/issue/944800/", "series": "https://www.comics.org/api/series/63051/"},
          {"api_url": "https://elsewhere.example/api/issue/5/", "series_name": "Saga (1990 series)", "descriptor": "3"}
        ]}
        """

    static let issue = """
        {"api_url": "https://www.comics.org/api/issue/944800/", "series_name": "Saga (2012 series)", "descriptor": "3",
         "number": "3", "volume": "", "variant_name": "", "title": "", "publication_date": "May 2012", "key_date": "2012-05-00",
         "price": "2.99 USD", "page_count": "32.000", "editing": "Eric Stephenson (credited) (coordinator)",
         "indicia_publisher": "Image Comics Inc.", "isbn": "", "barcode": "70985301166800311", "on_sale_date": "2012-05-16",
         "variant_of": null, "series": "https://www.comics.org/api/series/63051/",
         "story_set": [
           {"type": "cover", "title": "", "feature": "Saga", "script": "None", "pencils": "Fiona Staples (credited) (signed as FS)", "genre": "science fiction"},
           {"type": "comic story", "title": "Chapter Three", "feature": "Saga", "script": "Brian K. Vaughan (credited); ? [as B. K. V.]", "genre": "science fiction; fantasy"},
           {"type": "letters page", "title": "", "feature": "To Be Continued", "script": "Brian K. Vaughan (credited)", "letters": "typeset", "genre": ""}
         ],
         "cover": "https://files1.comics.org/img/gcd/covers_by_id/865/w400/865639.jpg"}
        """

    static func query(_ series: String, _ number: String?) -> LookupQuery {
        var metadata = BookMetadata(title: "x")
        metadata.series = series
        metadata.seriesNumber = number
        return LookupQuery(title: "x", comic: ComicQuery(metadata: metadata))
    }

    // GC1
    @Test func theSeriesAndNumberAreAllThatIsSentAndTheSeriesAskedForComesFirst() async throws {
        let http = FakeHTTP(data: Data(Self.list.utf8))
        let found = try await GCDProvider(http: http).search(Self.query("Saga (2012)", "3"))
        #expect(http.urls.map(\.absoluteString) == ["https://www.comics.org/api/series/name/Saga/issue/3/"])
        #expect(http.requests.first?.headers["Authorization"] == nil)
        #expect(http.limits.first?.redirectHosts == ["www.comics.org"])
        // The series of that name and run first; a variant and an address that is not its own are left out.
        #expect(found.map(\.id) == ["gcd:944800", "gcd:976698"])
        let first = try #require(found.first)
        #expect(first.metadata.series == "Saga (2012)" && first.metadata.seriesNumber == "3")
        #expect(first.metadata.title == "Saga #3" && first.hasMoreDetails && first.coverURL == nil)
        #expect(first.note == "Saga (2012 series) · May 2012")
        #expect(found[1].metadata.series == "DC Saga (2012)")
    }

    // GC2
    @Test func aNameIsWrittenAsTheAddressWantsItAndNothingIsAskedWithNoNumber() async throws {
        #expect(GCDProvider.forPath("Y: The Last Man") == "Y:%20The%20Last%20Man")
        #expect(GCDProvider.forPath("AC/DC? #1") == "AC%20DC%3F%20%231")
        #expect(GCDProvider.forPath(" .. ") == nil && GCDProvider.forPath("") == nil)
        let http = FakeHTTP(data: Data(Self.list.utf8))
        #expect(try await GCDProvider(http: http).search(Self.query("Watchmen", nil)).isEmpty)
        #expect(try await GCDProvider(http: http).search(LookupQuery(title: "Dune")).isEmpty)
        #expect(http.requests.isEmpty)
        // A collected volume is asked for by its number, and stays a volume.
        let volumes = try await GCDProvider(http: http).search(Self.query("Saga (2012)", "v3"))
        #expect(http.urls.last?.absoluteString == "https://www.comics.org/api/series/name/Saga/issue/3/")
        // Of what comes back, what is thick enough to be a volume is one; the issue of
        // the same number stays an issue. The series asked for still comes first.
        #expect(volumes.map(\.id) == ["gcd:944800", "gcd:976698"])
        #expect(volumes.map(\.metadata.seriesNumber) == ["3", "v3"])
        #expect(volumes.map(\.metadata.title) == ["Saga #3", "DC Saga Vol. 3"])
    }

    // GC3
    @Test func oneIssueGivesItsDetails() async throws {
        let listed = LookupCandidate(id: "gcd:944800", source: .gcd, metadata: BookMetadata(title: "Saga #3"), hasMoreDetails: true)
        let http = FakeHTTP(data: Data(Self.issue.utf8))
        let whole = try await GCDProvider(http: http).details(for: listed)
        #expect(http.urls.map(\.absoluteString) == ["https://www.comics.org/api/issue/944800/"])
        #expect(whole.metadata.title == "Chapter Three")
        #expect(whole.metadata.series == "Saga (2012)" && whole.metadata.seriesNumber == "3")
        #expect(whole.metadata.authors == ["Brian K. Vaughan"])
        #expect(whole.metadata.publisher == "Image Comics Inc." && whole.metadata.year == 2012)
        #expect(whole.metadata.genres == ["Science fiction", "Fantasy"])
        #expect(whole.metadata.isbn == nil)
        // No cover is taken from it: its pictures are not given to a program that asks.
        #expect(whole.coverURL == nil && whole.thumbnailURL == nil)
        #expect(whole.note == "May 2012 · 2.99 USD · 32 pages")
        #expect(!whole.hasMoreDetails)
        #expect(GCDProvider.people("Alan Moore (credited); Dave Gibbons [as D. G.]; None; ?; typeset") == ["Alan Moore", "Dave Gibbons"])
    }

    // GC4
    @Test func beingAskedTooOftenAndAnAnswerThatIsNoAnswerAreSaid() async {
        await #expect(throws: LookupError.refused(status: 429)) {
            _ = try await GCDProvider(http: FakeHTTP(data: Data(), status: 429)).search(Self.query("Saga", "3"))
        }
        await #expect(throws: LookupError.unreadable) {
            _ = try await GCDProvider(http: FakeHTTP(data: Data("<html>".utf8))).search(Self.query("Saga", "3"))
        }
    }

    // GC5
    @Test func itIsASourceForComicsThatNeedsNoToken() async {
        #expect(LookupSource.gcd.isForComics && !LookupSource.gcd.needsToken)
        #expect(LookupSource.metron.isForComics && LookupSource.metron.needsToken)
        let http = FakeHTTP { url in (Data((url.host == "www.comics.org" ? Self.list : #"{"docs": []}"#).utf8), 200) }
        let service = LookupService.standard(LookupConfiguration(sources: [.openLibrary, .gcd], audibleStores: []), http: http)
        let comic = await service.search(Self.query("Saga (2012)", "3"), preferAudio: false, language: nil)
        #expect(comic.searched == [.gcd])
        let book = await service.search(LookupQuery(title: "Dune"), preferAudio: false, language: nil)
        #expect(book.searched == [.openLibrary])
        #expect(!LookupService.coverHosts.contains("files1.comics.org"))
    }
}

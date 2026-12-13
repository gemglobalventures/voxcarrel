import Foundation
import Testing
import VoxCarrelCore
import VoxCarrelFixtures

@testable import VoxCarrelAppCore

private let seriesName = "Tidewater Chronicles"

/// Check Series when a source does not answer or has no list: the next is asked, and
/// a check again keeps to the list's own source. The demo library has three books of
/// "Tidewater Chronicles", numbered 1 to 3. Nothing reaches the network.
@MainActor
@Suite struct AppModelSeriesFallbackTests {
    private static let search = #"{"search":[{"id":"Q200","label":"Tidewater Chronicles","description":"series of novels"}]}"#

    private static func row(_ series: String, _ book: String, _ label: String, _ ordinal: String?) -> String {
        let place = ordinal.map { ",\"ordinal\":{\"value\":\"\($0)\"}" } ?? ""
        return "{\"s\":{\"value\":\"http://www.wikidata.org/entity/\(series)\"},\"book\":{\"value\":\"http://www.wikidata.org/entity/\(book)\"},"
            + "\"bookLabel\":{\"value\":\"\(label)\"},\"authorLabel\":{\"value\":\"Ines Calloway\"}\(place)}"
    }

    private static func answer(_ rows: [String]) -> String { "{\"results\":{\"bindings\":[" + rows.joined(separator: ",") + "]}}" }

    private static let books = answer([
        row("Q200", "Q201", "Salt Road", "1"), row("Q200", "Q202", "The Drowned Bell", "2"),
        row("Q200", "Q203", "Harbour of Glass", "3"), row("Q200", "Q204", "The Glass Tide", "4"),
    ])

    private static let onAudible = FakeCatalogue.Series(id: "B0TIDEWATR", title: seriesName, members: [
        .init(asin: "B0SALTROAD", title: "Salt Road", number: "1"),
        .init(asin: "B0DROWNBEL", title: "The Drowned Bell", number: "2"),
        .init(asin: "B0HARBOURG", title: "Harbour of Glass", number: "3"),
        .init(asin: "B0GLASSTID", title: "The Glass Tide", number: "4"),
        .init(asin: "B0LANTERNR", title: "Lantern Reef", number: "5"),
    ])

    /// A demo library showing its series. Audible lists `audible`; Wikidata, which may
    /// be asked unless `wikidata` is false, answers with `books`.
    private func shown(
        audible: [FakeCatalogue.Series] = [], wikidata: Bool = true, search: String = search, books: String = books
    ) async throws -> Harness {
        let h = try await Harness.demo(start: false)
        h.model.audibleStore = .us
        h.model.otherAudibleStores = []
        h.lookup.catalogue.set(audible)
        h.lookup.catalogue.setWikidata(search: search, books: books)
        await h.model.start()
        h.model.asksWikidataForSeries = wikidata
        h.model.sidebarSelection = .browse(.series, seriesName)
        await h.model.settle()
        return h
    }

    private func stored(_ h: Harness) -> SeriesLink? { h.model.shownSeries?.completeness?.link }

    private let audibleDown = SeriesPass(source: .audible, reason: .notReached)

    @Test func whenAudibleDoesNotAnswerWikidataIsAskedAndTheHeaderSaysSo() async throws {
        let h = try await shown(audible: [Self.onAudible])
        h.lookup.catalogue.failAudible(.notReachable)
        await h.model.checkSeries()
        #expect(h.model.alert == nil && h.model.busyLabel == nil)
        let link = try #require(stored(h))
        #expect(link.source == .wikidata && link.origin == .fallback && link.fellFrom == audibleDown)
        let header = try #require(h.model.seriesHeader)
        #expect(header.summary == "3 of 4 on Wikidata's list")
        #expect(header.fallbackNote == "Audible did not answer. This list is Wikidata's.")
    }

    @Test func aListFromTheFirstSourceHasNoSuchNote() async throws {
        let h = try await shown(audible: [Self.onAudible])
        await h.model.checkSeries()
        let link = try #require(stored(h))
        #expect(link.source == .audible && link.origin == .first && link.fellFrom == nil)
        #expect(h.model.seriesHeader?.fallbackNote == nil)
        #expect(h.lookup.catalogue.wikidataRequests.isEmpty)
    }

    @Test func whenNoSourceAnswersNothingIsKeptAndEachIsNamed() async throws {
        let h = try await shown(audible: [Self.onAudible])
        h.lookup.catalogue.fail(.notReachable)
        await h.model.checkSeries()
        #expect(h.model.alert == "Audible did not answer. Wikidata did not answer.")
        #expect(stored(h) == nil && h.model.busyLabel == nil)
    }

    @Test func aCheckAgainOfTheFirstSourcesListAsksNoOtherWhenItFails() async throws {
        let h = try await shown(audible: [Self.onAudible])
        await h.model.checkSeries()
        let before = try #require(h.model.shownSeries?.completeness)

        h.lookup.catalogue.failAudible(.notReachable)
        await h.model.checkSeries()
        #expect(h.model.alert == "Audible did not answer. The list you had is unchanged.")
        #expect(h.model.shownSeries?.completeness == before)
        #expect(h.lookup.catalogue.wikidataRequests.isEmpty)
    }

    @Test func aFallbackGoesBackToTheFirstSourceWhenItAnswersAgain() async throws {
        let h = try await shown(audible: [Self.onAudible])
        h.lookup.catalogue.failAudible(.notReachable)
        await h.model.checkSeries()
        #expect(stored(h)?.source == .wikidata)

        h.lookup.catalogue.failAudible(nil)
        await h.model.checkSeries()
        #expect(h.model.alert == nil)
        let link = try #require(stored(h))
        #expect(link.source == .audible && link.origin == .first && link.fellFrom == nil)
        #expect(h.model.seriesHeader?.fallbackNote == nil)
        #expect(h.model.seriesHeader?.summary == "3 of 5 on Audible's list")
    }

    @Test func aFallbackStaysWhileTheFirstSourceStillDoesNotAnswer() async throws {
        let h = try await shown(audible: [Self.onAudible])
        h.lookup.catalogue.failAudible(.notReachable)
        await h.model.checkSeries()
        await h.model.checkSeries()
        #expect(h.model.alert == nil)
        let link = try #require(stored(h))
        #expect(link.source == .wikidata && link.origin == .fallback && link.fellFrom == audibleDown)
    }

    @Test func withWikidataOffNothingIsSentToIt() async throws {
        let h = try await shown(audible: [Self.onAudible], wikidata: false)
        h.lookup.catalogue.failAudible(.notReachable)
        await h.model.checkSeries()
        #expect(h.model.alert == "Audible did not answer.")
        #expect(h.lookup.catalogue.wikidataRequests.isEmpty && stored(h) == nil)
    }

    @Test func aSecondSourcesSeriesOfTheSameNameThatHoldsNoneOfTheBooksIsNotKept() async throws {
        let other = Self.answer([Self.row("Q200", "Q901", "Low Water", "1"), Self.row("Q200", "Q902", "Spring Tide", "2")])
        let h = try await shown(audible: [Self.onAudible], books: other)
        h.lookup.catalogue.failAudible(.notReachable)
        await h.model.checkSeries()
        #expect(h.model.alert == "Audible did not answer. Wikidata does not list this series.")
        #expect(stored(h) == nil)
    }

    @Test func aSeriesChosenFromTheSecondSourceIsKeptAsAFallback() async throws {
        let two = #"{"search":[{"id":"Q200","label":"Tidewater Chronicles"},{"id":"Q300","label":"Tidewater Chronicles"}]}"#
        let both = Self.answer([
            Self.row("Q200", "Q201", "Salt Road", "1"), Self.row("Q200", "Q202", "The Drowned Bell", "2"),
            Self.row("Q300", "Q301", "Low Water", "1"), Self.row("Q300", "Q302", "Spring Tide", "2"),
        ])
        let h = try await shown(search: two, books: both)
        await h.model.checkSeries()
        let choices = try #require(h.model.seriesChoices)
        #expect(choices.map(\.id) == ["wikidata:Q200", "wikidata:Q300"])
        #expect(stored(h) == nil)

        await h.model.chooseSeries("wikidata:Q200")
        let link = try #require(stored(h))
        #expect(link.source == .wikidata && link.sourceSeriesId == "Q200" && link.origin == .fallback)
        #expect(link.fellFrom == SeriesPass(source: .audible, reason: .noSeries))
        #expect(h.model.seriesHeader?.fallbackNote == "Audible does not list this series. This list is Wikidata's.")
    }

    @Test func aListAskedOfWikidataByHandIsTheOwnersChoiceAndIsCheckedAgainThere() async throws {
        let h = try await shown(audible: [Self.onAudible])
        await h.model.checkSeries(on: .wikidata)
        let link = try #require(stored(h))
        #expect(link.source == .wikidata && link.origin == .chosen && link.fellFrom == nil)
        #expect(h.model.seriesHeader?.fallbackNote == nil)

        // Checked again, it is Wikidata that is asked, and Audible is sent nothing.
        func ofAudible() -> Int { h.lookup.catalogue.requests.count - h.lookup.catalogue.wikidataRequests.count }
        let asked = ofAudible()
        await h.model.checkSeries()
        #expect(stored(h)?.source == .wikidata && stored(h)?.origin == .chosen)
        #expect(ofAudible() == asked)
    }

    @Test func aListWhoseOwnSourceIsOffIsNotCheckedAgainstAnother() async throws {
        let h = try await shown(audible: [Self.onAudible])
        await h.model.checkSeries(on: .wikidata)
        let before = try #require(h.model.shownSeries?.completeness)
        h.model.asksWikidataForSeries = false
        let sent = h.lookup.catalogue.requests.count
        await h.model.checkSeries()
        #expect(h.model.alert == "This list is Wikidata's. Turn on Wikidata under Series in Settings to check it again.")
        #expect(h.model.shownSeries?.completeness == before && h.lookup.catalogue.requests.count == sent)
        #expect(h.model.busyLabel == nil)
    }

    // MARK: Choosing a source by hand

    @Test func theSourcesThatMayBeAskedAreOfferedInOrderAndTheListsOwnIsMarked() async throws {
        let h = try await shown(audible: [Self.onAudible])
        var choices = try #require(h.model.seriesHeader?.sourceChoices)
        #expect(choices.map(\.id) == [.audible, .wikidata])
        #expect(choices.map(\.title) == ["Check on Audible", "Check on Wikidata"])
        #expect(choices.map(\.isCurrent) == [false, false])

        await h.model.checkSeries()
        choices = try #require(h.model.seriesHeader?.sourceChoices)
        #expect(choices.map(\.isCurrent) == [true, false])

        // With one source there is no choice to offer.
        h.model.asksWikidataForSeries = false
        #expect(h.model.seriesHeader?.sourceChoices.isEmpty == true)
        h.model.asksWikidataForSeries = true
        // The list is Audible's, which may no longer be asked: the one that may is offered.
        h.model.setLookupSource(.audible, on: false)
        await h.model.settle()
        #expect(h.model.seriesHeader?.sourceChoices.map(\.id) == [.wikidata])
    }

    // A list whose own source has been turned off can still be moved to the one that is on.
    @Test func aListWhoseOwnSourceIsOffCanBeMovedToAnotherByHand() async throws {
        let h = try await shown(audible: [Self.onAudible])
        await h.model.checkSeries(on: .wikidata)
        h.model.asksWikidataForSeries = false
        let choices = try #require(h.model.seriesHeader?.sourceChoices)
        #expect(choices.map(\.id) == [.audible] && choices.map(\.isCurrent) == [false])
        await h.model.checkSeries(on: .audible)
        #expect(h.model.alert == nil && stored(h)?.source == .audible && stored(h)?.origin == .chosen)
        // The list is now the one source's own: there is no choice left to offer.
        #expect(h.model.seriesHeader?.sourceChoices.isEmpty == true)
    }

    @Test func aSourceThatIsNotOfferedIsNotAsked() async throws {
        let h = try await shown(audible: [Self.onAudible])
        let sent = h.lookup.catalogue.requests.count
        await h.model.checkSeries(on: .hardcover)
        h.model.asksWikidataForSeries = false
        await h.model.checkSeries(on: .wikidata)
        #expect(h.lookup.catalogue.requests.count == sent && h.model.alert == nil && stored(h) == nil)
    }

    @Test func askingASourceByHandThatHasNoListLeavesTheListAsItWas() async throws {
        let h = try await shown(audible: [Self.onAudible], search: #"{"search":[]}"#)
        await h.model.checkSeries()
        let before = try #require(h.model.shownSeries?.completeness)
        await h.model.checkSeries(on: .wikidata)
        #expect(h.model.alert == "Wikidata does not list this series. The list you had is unchanged.")
        #expect(h.model.shownSeries?.completeness == before)
    }

    @Test func aChosenListIsCheckedAgainOnlyAgainstItsOwnSource() async throws {
        let h = try await shown(audible: [Self.onAudible])
        await h.model.checkSeries(on: .wikidata)
        let before = try #require(h.model.shownSeries?.completeness)
        func ofAudible() -> Int { h.lookup.catalogue.requests.count - h.lookup.catalogue.wikidataRequests.count }
        let asked = ofAudible()

        h.lookup.catalogue.failWikidata(.notReachable)
        await h.model.checkSeries()
        #expect(h.model.alert == "Wikidata did not answer. The list you had is unchanged.")
        #expect(h.model.shownSeries?.completeness == before && ofAudible() == asked)
    }

    @Test func aListAskedForByHandIsKeptThoughItHoldsNoneOfTheBooks() async throws {
        let other = Self.answer([Self.row("Q200", "Q901", "Low Water", "1"), Self.row("Q200", "Q902", "Spring Tide", "2")])
        let h = try await shown(audible: [Self.onAudible], books: other)
        await h.model.checkSeries(on: .wikidata)
        #expect(h.model.alert == nil)
        #expect(stored(h)?.source == .wikidata && stored(h)?.origin == .chosen)
        #expect(h.model.seriesHeader?.summary == "0 of 2 on Wikidata's list")
    }

    @Test func aListChosenByHandCanBeChangedBackByHand() async throws {
        let h = try await shown(audible: [Self.onAudible])
        await h.model.checkSeries(on: .wikidata)
        #expect(h.model.seriesHeader?.sourceChoices.map(\.isCurrent) == [false, true])
        await h.model.checkSeries(on: .audible)
        #expect(stored(h)?.source == .audible && stored(h)?.origin == .chosen)
        #expect(h.model.seriesHeader?.summary == "3 of 5 on Audible's list")
    }

    // MARK: A list that is not Audible's

    /// A demo library showing its series, which has this list from Hardcover: the first
    /// book under another number, one the library lacks, and not the others.
    private func withHardcoverList() async throws -> Harness {
        let h = try await Harness.demo(start: false)
        let service = LibraryService(store: try h.store())
        let list = SeriesList(
            source: .hardcover, id: "tidewater-chronicles", title: seriesName, store: nil,
            editions: [
                SeriesEdition(id: "salt-road", title: "Salt Road", number: "7", sort: 7, isbn: "9780735215955"),
                SeriesEdition(id: "the-glass-tide", title: "The Glass Tide", number: "8", sort: 8, authors: ["Ines Calloway"]),
            ], folds: false)
        try service.saveSeriesList(list, forSeries: seriesName, now: Date(timeIntervalSince1970: 1_800_000_000), origin: .first, fellFrom: nil)
        h.model.audibleStore = .us
        await h.model.start()
        h.model.sidebarSelection = .browse(.series, seriesName)
        await h.model.settle()
        return h
    }

    @Test func aHardcoverListIsWordedAsHardcovers() async throws {
        let h = try await withHardcoverList()
        let header = try #require(h.model.seriesHeader)
        #expect(header.summary == "1 of 2 on Hardcover's list" && header.numbersTitle == "Use Hardcover's Numbers")
        #expect(header.source?.hasPrefix("Tidewater Chronicles · Hardcover · checked ") == true)
        let salt = try #require(h.model.rows.first { $0.book.title == "Salt Road" })
        #expect(salt.seriesNote == "Hardcover: #7")
        let other = try #require(h.model.rows.first { $0.book.title == "The Drowned Bell" })
        #expect(other.seriesNote == "Not on Hardcover's list")
    }

    @Test func aBookMissingFromAHardcoverListOpensOnHardcoverAndIsNotAddedAsAnAudibleBook() async throws {
        let h = try await withHardcoverList()
        let row = try #require(h.model.rows.first { $0.isMissing && $0.book.title == "The Glass Tide" })
        #expect(row.missingText == "On Hardcover's list, not in your library")
        let actions = try #require(h.model.missingActions(for: [row.id]))
        #expect(!actions.canAdd && actions.canShow && actions.canSetHidden && actions.showTitle == "Show on Hardcover")
        h.model.showMissingOnAudible(for: [row.id])
        #expect(h.opener.openedWeb.last?.absoluteString == "https://hardcover.app/books/the-glass-tide")
        await h.model.addMissingAsAudibleBook(for: [row.id])
        #expect(h.model.rows.filter(\.isMissing).count == 1)
    }

    // MARK: Hardcover, for an owner who has linked it

    private static let hardcoverFound: [String: Any] = ["data": ["search": ["results": ["found": 1, "hits": [
        ["document": ["id": "12", "name": "Tidewater Chronicles", "slug": "tidewater-chronicles", "author_name": "Ines Calloway", "books_count": 4]],
    ]]]]]

    private static let hardcoverBooks: [String: Any] = ["data": ["book_series": [
        (1.0, "Salt Road"), (2.0, "The Drowned Bell"), (3.0, "Harbour of Glass"), (4.0, "The Glass Tide"),
    ].map { place, title -> [String: Any] in
        ["position": place, "book": ["id": Int(place), "title": title, "slug": title.lowercased().replacingOccurrences(of: " ", with: "-"), "users_count": 9]]
    }]]

    /// Links Hardcover, which then answers with `found` and `books`; `status` is what it answers with.
    private func link(_ h: Harness, status: Int = 200) {
        let keys = InMemoryHardcoverKeyStore()
        try? keys.save(HardcoverSession(accessToken: "hc_at_one", refreshToken: "hc_rt_one", expiresAt: Date().addingTimeInterval(86_400 * 6)))
        h.model.hardcoverBuiltInClientId = "client-of-a-test"
        h.model.useHardcoverKeys(keys)
        let dead: [String: Any] = ["error": "invalid_token", "error_description": "Token is not associated with a user"]
        h.audible.answer(bodyContaining: "query SeriesSearch", with: status == 200 ? Self.hardcoverFound : dead, status: status)
        h.audible.answer(bodyContaining: "query SeriesBooks", with: status == 200 ? Self.hardcoverBooks : dead, status: status)
    }

    private func askedOfHardcover(_ h: Harness) -> Int { h.audible.asked.count { $0.url?.host == "api.hardcover.app" } }

    @Test func hardcoverIsNotAskedByAnOwnerWhoHasNotLinkedIt() async throws {
        let h = try await shown(audible: [Self.onAudible])
        h.lookup.catalogue.failAudible(.notReachable)
        #expect(h.model.seriesHeader?.sourceChoices.map(\.id) == [.audible, .wikidata])
        await h.model.checkSeries()
        #expect(stored(h)?.source == .wikidata && askedOfHardcover(h) == 0)
        await h.model.checkSeries(on: .hardcover)
        #expect(stored(h)?.source == .wikidata && askedOfHardcover(h) == 0)
    }

    @Test func aLinkedHardcoverIsAskedAfterAudibleAndBeforeWikidata() async throws {
        let h = try await shown(audible: [Self.onAudible])
        link(h)
        #expect(h.model.seriesHeader?.sourceChoices.map(\.id) == [.audible, .hardcover, .wikidata])
        h.lookup.catalogue.failAudible(.notReachable)
        await h.model.checkSeries()
        #expect(h.model.alert == nil && h.model.busyLabel == nil)
        let link = try #require(stored(h))
        #expect(link.source == .hardcover && link.sourceSeriesId == "12" && link.origin == .fallback && link.fellFrom == audibleDown)
        let header = try #require(h.model.seriesHeader)
        #expect(header.summary == "3 of 4 on Hardcover's list")
        #expect(header.fallbackNote == "Audible did not answer. This list is Hardcover's.")
        #expect(h.lookup.catalogue.wikidataRequests.isEmpty)
        // The book the library does not have opens on Hardcover.
        let missing = try #require(h.model.shownSeries?.completeness?.missing.first)
        #expect(missing.entry.preferred.id == "the-glass-tide")
    }

    @Test func aHardcoverSignInThatHasEndedIsPassedOverForWikidata() async throws {
        let h = try await shown(audible: [Self.onAudible])
        link(h, status: 401)
        h.lookup.catalogue.failAudible(.notReachable)
        await h.model.checkSeries()
        #expect(h.model.alert == nil)
        let link = try #require(stored(h))
        #expect(link.source == .wikidata && link.origin == .fallback)
        #expect(h.model.seriesHeader?.fallbackNote == "Hardcover needs linking again. This list is Wikidata's.")
    }

    @Test func aSeriesCanBeCheckedOnHardcoverByHand() async throws {
        let h = try await shown(audible: [Self.onAudible])
        link(h)
        await h.model.checkSeries()
        #expect(stored(h)?.source == .audible && askedOfHardcover(h) == 0)
        await h.model.checkSeries(on: .hardcover)
        #expect(h.model.alert == nil && stored(h)?.source == .hardcover && stored(h)?.origin == .chosen)
        // Checked again, it is Hardcover that is asked, and no other.
        let before = (h.lookup.catalogue.requests.count, askedOfHardcover(h))
        await h.model.checkSeries()
        #expect(stored(h)?.source == .hardcover && h.lookup.catalogue.requests.count == before.0 && askedOfHardcover(h) == before.1 + 2)
    }

    // A list that is Hardcover's, for an owner who has since unlinked it.
    @Test func aHardcoverListIsNotCheckedOnceHardcoverIsUnlinked() async throws {
        let h = try await shown(audible: [Self.onAudible])
        link(h)
        await h.model.checkSeries(on: .hardcover)
        h.model.useHardcoverKeys(InMemoryHardcoverKeyStore())
        let asked = askedOfHardcover(h)
        await h.model.checkSeries()
        #expect(h.model.alert == "This list is Hardcover's. Link Hardcover in Settings to check it again.")
        #expect(stored(h)?.source == .hardcover && askedOfHardcover(h) == asked)
    }
}

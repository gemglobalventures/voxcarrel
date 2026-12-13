import Foundation
import Testing
@testable import VoxCarrelCore

/// Which sources a check asks, in what order, and what it keeps.
@Suite struct SeriesCheckTests {
    /// A source that answers as told, and counts how often it is asked.
    final class Stub: SeriesListSource, @unchecked Sendable {
        let source: SeriesSource
        var finding: Result<SeriesFinding, any Error>
        var listing: Result<SeriesList, any Error>?
        private(set) var asked = 0
        /// Run when it is asked, before it answers.
        var whenAsked: @Sendable () -> Void = {}

        init(_ source: SeriesSource, _ finding: Result<SeriesFinding, any Error>, list: SeriesList? = nil) {
            self.source = source
            self.finding = finding
            listing = list.map { .success($0) }
        }

        func find(_ query: SeriesQuery) async throws -> SeriesFinding {
            asked += 1
            whenAsked()
            return try finding.get()
        }

        func list(_ candidate: SeriesCandidate) async throws -> SeriesList {
            if let known = candidate.known { return known }
            return try #require(listing).get()
        }
    }

    static func list(_ source: SeriesSource, _ titles: [String] = ["Salt Road", "The Glass Tide"]) -> SeriesList {
        SeriesList(
            source: source, id: "id-\(source.rawValue)", title: "Tidewater", store: source == .audible ? .us : nil,
            editions: titles.enumerated().map { SeriesEdition(id: "\(source.rawValue)-\($0)", title: $1, number: "\($0 + 1)", sort: Double($0 + 1)) },
            folds: source == .audible)
    }

    static func candidate(_ source: SeriesSource, id: String? = nil) -> SeriesCandidate {
        SeriesCandidate(source: source, id: id ?? "id-\(source.rawValue)", title: "Tidewater", store: source == .audible ? .us : nil)
    }

    /// A source that has the series, with a list.
    static func has(_ source: SeriesSource, _ titles: [String] = ["Salt Road", "The Glass Tide"]) -> Stub {
        Stub(source, .success(.one(candidate(source))), list: list(source, titles))
    }

    static func fails(_ source: SeriesSource, _ error: any Error) -> Stub { Stub(source, .failure(error)) }

    let query = SeriesQuery(name: "Tidewater", books: [SeriesQueryBook(title: "Salt Road", author: "Ines Calloway")])
    static let all: [SeriesSource] = [.audible, .hardcover, .wikidata]

    static func link(_ source: SeriesSource, _ origin: SeriesLinkOrigin, fellFrom: SeriesPass? = nil) -> SeriesLink {
        SeriesLink(
            seriesName: "Tidewater", sourceSeriesId: "x", sourceSeriesTitle: "Tidewater", store: source == .audible ? .us : nil,
            checkedAt: Date(timeIntervalSinceReferenceDate: 1), source: source, origin: origin, fellFrom: fellFrom)
    }

    private func run(_ sources: [Stub], origin: SeriesLinkOrigin = .first, matches: @escaping @Sendable (SeriesList) -> Bool = { _ in true })
        async throws -> SeriesCheckOutcome
    {
        try await SeriesCheck.run(sources, query: query, origin: origin, matches: matches)
    }

    // MARK: Which sources

    @Test func aSeriesNeverCheckedAsksEverySourceThatMayBeAsked() {
        let plan = SeriesCheck.plan(stored: nil, allowed: Self.all, chosenByHand: nil)
        #expect(plan.sources == Self.all && plan.origin == .first)
    }

    @Test func aFirstSourcesListIsCheckedAgainAgainstThatSourceOnly() {
        let plan = SeriesCheck.plan(stored: Self.link(.audible, .first), allowed: Self.all, chosenByHand: nil)
        #expect(plan.sources == [.audible] && plan.origin == .first)
    }

    @Test func aChosenListIsCheckedAgainAgainstThatSourceOnly() {
        let plan = SeriesCheck.plan(stored: Self.link(.wikidata, .chosen), allowed: Self.all, chosenByHand: nil)
        #expect(plan.sources == [.wikidata] && plan.origin == .chosen)
    }

    @Test func aFallbackIsCheckedAgainFromTheTop() {
        let was = Self.link(.wikidata, .fallback, fellFrom: SeriesPass(source: .audible, reason: .notReached))
        let plan = SeriesCheck.plan(stored: was, allowed: Self.all, chosenByHand: nil)
        #expect(plan.sources == Self.all && plan.origin == .first)
    }

    @Test func aFirstSourcesListWhoseSourceMayNoLongerBeAskedStartsFromTheTop() {
        let plan = SeriesCheck.plan(stored: Self.link(.audible, .first), allowed: [.hardcover, .wikidata], chosenByHand: nil)
        #expect(plan.sources == [.hardcover, .wikidata] && plan.origin == .first)
    }

    @Test func aChosenListWhoseSourceMayNoLongerBeAskedAsksNothing() {
        let plan = SeriesCheck.plan(stored: Self.link(.wikidata, .chosen), allowed: [.audible], chosenByHand: nil)
        #expect(plan.sources.isEmpty && plan.origin == .chosen)
    }

    @Test func aSourceChosenByHandIsTheOnlyOneAsked() {
        let plan = SeriesCheck.plan(stored: Self.link(.audible, .first), allowed: Self.all, chosenByHand: .hardcover)
        #expect(plan.sources == [.hardcover] && plan.origin == .chosen)
        #expect(SeriesCheck.plan(stored: nil, allowed: [.audible], chosenByHand: .hardcover).sources.isEmpty)
    }

    // MARK: Falling to the next

    @Test func theFirstSourcesListIsKeptAndNoOtherIsAsked() async throws {
        let (audible, wikidata) = (Self.has(.audible), Self.has(.wikidata))
        let outcome = try await run([audible, wikidata], matches: { _ in false })
        // The first source's list is kept whatever it matches.
        #expect(outcome == .keep(Self.list(.audible), origin: .first, fellFrom: nil))
        #expect(wikidata.asked == 0)
    }

    @Test(arguments: [
        (LookupError.notReachable, SeriesPassReason.notReached), (.refused(status: 503), .refused), (.unreadable, .unreadable),
    ])
    func aSourceThatFailsIsPassedOverAndTheNextAsked(_ error: LookupError, _ reason: SeriesPassReason) async throws {
        let (audible, wikidata) = (Self.fails(.audible, error), Self.has(.wikidata))
        let outcome = try await run([audible, wikidata])
        #expect(outcome == .keep(
            Self.list(.wikidata), origin: .fallback, fellFrom: SeriesPass(source: .audible, reason: reason)))
        #expect(audible.asked == 1 && wikidata.asked == 1)
    }

    @Test func aSourceWithNoSuchSeriesIsPassedOver() async throws {
        let outcome = try await run([Stub(.audible, .success(.none)), Self.has(.wikidata)])
        #expect(outcome == .keep(
            Self.list(.wikidata), origin: .fallback, fellFrom: SeriesPass(source: .audible, reason: .noSeries)))
    }

    @Test func aSourceWithAnEmptyListIsPassedOver() async throws {
        let outcome = try await run([Self.has(.audible, []), Self.has(.wikidata)])
        #expect(outcome == .keep(
            Self.list(.wikidata), origin: .fallback, fellFrom: SeriesPass(source: .audible, reason: .emptyList)))
    }

    @Test func aSourceWhoseListCannotBeReadIsPassedOver() async throws {
        let audible = Stub(.audible, .success(.one(Self.candidate(.audible))))
        audible.listing = .failure(LookupError.notReachable)
        let outcome = try await run([audible, Self.has(.wikidata)])
        #expect(outcome == .keep(
            Self.list(.wikidata), origin: .fallback, fellFrom: SeriesPass(source: .audible, reason: .notReached)))
    }

    @Test func severalToChooseBetweenStopTheCheckThere() async throws {
        let two = [Self.candidate(.audible, id: "one"), Self.candidate(.audible, id: "two")]
        let wikidata = Self.has(.wikidata)
        let outcome = try await run([Stub(.audible, .success(.several(two))), wikidata])
        #expect(outcome == .choose(two, passed: []))
        #expect(wikidata.asked == 0)
    }

    @Test func aLaterSourcesListThatMatchesNoBookIsPassedOver() async throws {
        let hardcover = Self.has(.hardcover, ["Another Book Altogether"])
        let wikidata = Self.has(.wikidata)
        let outcome = try await run([Self.fails(.audible, LookupError.notReachable), hardcover, wikidata]) { list in
            list.editions.contains { $0.title == "Salt Road" }
        }
        #expect(outcome == .keep(
            Self.list(.wikidata), origin: .fallback, fellFrom: SeriesPass(source: .audible, reason: .notReached)))
        #expect(hardcover.asked == 1 && wikidata.asked == 1)

        let none = try await run([Self.fails(.audible, LookupError.notReachable), Self.has(.wikidata)]) { _ in false }
        #expect(none == .nothing(passed: [
            SeriesPass(source: .audible, reason: .notReached), SeriesPass(source: .wikidata, reason: .noMatch),
        ]))
    }

    @Test func whenEverySourceFailsNothingIsKeptAndEachIsNamedInOrder() async throws {
        let outcome = try await run([
            Self.fails(.audible, LookupError.notReachable), Self.fails(.hardcover, LookupError.refused(status: 500)),
            Stub(.wikidata, .success(.none)),
        ])
        #expect(outcome == .nothing(passed: [
            SeriesPass(source: .audible, reason: .notReached), SeriesPass(source: .hardcover, reason: .refused),
            SeriesPass(source: .wikidata, reason: .noSeries),
        ]))
    }

    @Test func aSignInThatNoLongerWorksIsTheOnePassedThatIsKept() async throws {
        let outcome = try await run([
            Self.fails(.audible, LookupError.notReachable), Self.fails(.hardcover, HardcoverError.signedOut), Self.has(.wikidata),
        ])
        #expect(outcome == .keep(
            Self.list(.wikidata), origin: .fallback, fellFrom: SeriesPass(source: .hardcover, reason: .needsLinking)))
    }

    @Test func aChosenSourceThatFailsLeavesNothingAndItsListKeepsThatOrigin() async throws {
        #expect(try await run([Self.fails(.wikidata, LookupError.notReachable)], origin: .chosen)
            == .nothing(passed: [SeriesPass(source: .wikidata, reason: .notReached)]))
        // The owner asked for this source: its list is kept whatever it matches.
        #expect(try await run([Self.has(.wikidata)], origin: .chosen, matches: { _ in false })
            == .keep(Self.list(.wikidata), origin: .chosen, fellFrom: nil))
    }

    @Test func aCheckThatIsCancelledAsksNoFurtherSource() async throws {
        let audible = Self.fails(.audible, LookupError.notReachable)
        let wikidata = Self.has(.wikidata)
        let sources = [audible, wikidata]
        let query = query
        let task = Task { try await SeriesCheck.run(sources, query: query, origin: .first, matches: { _ in true }) }
        audible.whenAsked = { task.cancel() }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(wikidata.asked == 0)
    }

    @Test func aListHoldsABookOfTheLibrarysWhenOneOfItsEntriesIsThatBook() {
        let books = [LibrarySeriesBook(id: 1, title: "Salt Road", number: "1", asins: [])]
        #expect(SeriesCheck.holds(Self.list(.wikidata), anyOf: books))
        #expect(!SeriesCheck.holds(Self.list(.wikidata, ["Another Book Altogether"]), anyOf: books))
        #expect(!SeriesCheck.holds(Self.list(.wikidata), anyOf: []))
    }

    // MARK: The words

    @Test func theHeaderSaysWhoseListAFallbackIsAndWhy() {
        func note(_ kept: SeriesSource, _ passed: SeriesSource, _ reason: SeriesPassReason) -> String? {
            SeriesCheck.headerNote(for: Self.link(kept, .fallback, fellFrom: SeriesPass(source: passed, reason: reason)))
        }
        #expect(note(.hardcover, .audible, .notReached) == "Audible did not answer. This list is Hardcover's.")
        #expect(note(.wikidata, .audible, .refused) == "Audible did not answer. This list is Wikidata's.")
        #expect(note(.wikidata, .audible, .unreadable) == "Audible did not answer. This list is Wikidata's.")
        #expect(note(.wikidata, .audible, .noSeries) == "Audible does not list this series. This list is Wikidata's.")
        #expect(note(.wikidata, .audible, .emptyList) == "Audible does not list this series. This list is Wikidata's.")
        #expect(note(.wikidata, .hardcover, .noMatch) == "Hardcover does not list this series. This list is Wikidata's.")
        #expect(note(.wikidata, .hardcover, .needsLinking) == "Hardcover needs linking again. This list is Wikidata's.")
        #expect(SeriesCheck.headerNote(for: Self.link(.audible, .first)) == nil)
        #expect(SeriesCheck.headerNote(for: Self.link(.wikidata, .chosen)) == nil)
    }

    @Test func theAlertNamesEachSourceThatWasPassed() {
        let passed = [SeriesPass(source: .audible, reason: .notReached), SeriesPass(source: .wikidata, reason: .noSeries)]
        #expect(SeriesCheck.alert(passed: passed, hadList: true)
            == "Audible did not answer. Wikidata does not list this series. The list you had is unchanged.")
        #expect(SeriesCheck.alert(passed: passed, hadList: false)
            == "Audible did not answer. Wikidata does not list this series.")
        #expect(SeriesCheck.alert(passed: [SeriesPass(source: .hardcover, reason: .needsLinking)], hadList: false)
            == "Hardcover needs linking again.")
    }

    @Test func whatAChoiceIsKeptAs() {
        #expect(SeriesCheck.kept(after: [], planned: .first).origin == .first)
        let passed = [SeriesPass(source: .audible, reason: .noSeries)]
        #expect(SeriesCheck.kept(after: passed, planned: .first).origin == .fallback)
        #expect(SeriesCheck.kept(after: passed, planned: .first).fellFrom == passed[0])
        #expect(SeriesCheck.kept(after: passed, planned: .chosen).origin == .chosen)
        #expect(SeriesCheck.kept(after: passed, planned: .chosen).fellFrom == nil)
    }
}

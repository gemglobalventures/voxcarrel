import Foundation

/// What one search found, across every source.
public struct LookupResults: Equatable, Sendable {
    /// Best first.
    public var candidates: [LookupCandidate]
    /// Sources that could not answer.
    public var failures: [LookupSource: LookupError]
    /// Sources that were asked.
    public var searched: [LookupSource]
    /// How many of `candidates` each source that answered found; 0 for one that found none.
    public var found: [LookupSource: Int]
    /// Whether each candidate is the book's own edition, by candidate id. Empty when the
    /// search was not told which book it was for.
    public var verdicts: [String: EditionVerdict]
    /// The sources that found nothing read by the narrator asked for and searched again
    /// without the name, with that name: what they found are other editions.
    public var narratorNotFound: [LookupSource: String]

    public init(
        candidates: [LookupCandidate] = [], failures: [LookupSource: LookupError] = [:], searched: [LookupSource] = [],
        found: [LookupSource: Int] = [:], verdicts: [String: EditionVerdict] = [:],
        narratorNotFound: [LookupSource: String] = [:]
    ) {
        self.candidates = candidates
        self.failures = failures
        self.searched = searched
        self.found = found
        self.verdicts = verdicts
        self.narratorNotFound = narratorNotFound
    }
}

/// Which sources a lookup asks, and which Audible stores.
public struct LookupConfiguration: Equatable, Sendable {
    /// The sources that are on. One that is not here is never contacted.
    public var sources: Set<LookupSource>
    /// The Audible stores to ask, the user's own first. A store named twice is asked once.
    public var audibleStores: [AudibleStore]
    /// The owner's own token for Metron; nil when there is none. With none, Metron is
    /// never contacted, whether or not it is on.
    public var metronToken: String?

    public init(sources: Set<LookupSource>, audibleStores: [AudibleStore], metronToken: String? = nil) {
        self.metronToken = metronToken
        self.sources = sources
        var seen: Set<AudibleStore> = []
        self.audibleStores = audibleStores.filter { seen.insert($0).inserted }
    }
}

/// Asks every lookup source at once, ranks what they found, and fetches covers.
/// Nothing here touches the library: results are only ever handed back.
public struct LookupService: Sendable {
    let providers: [any LookupProvider]
    private let http: any HTTPFetching
    /// The Audible stores a series is asked of, the user's own first; none when Audible is off.
    let audibleStores: [AudibleStore]

    /// The only hosts a cover is downloaded from: the ones the providers produce.
    static let coverHosts: Set<String> = [
        "covers.openlibrary.org", "m.media-amazon.com", "images-na.ssl-images-amazon.com",
        MetronProvider.host, MetronProvider.coverHost, GCDProvider.coverHost,
    ]
    static let coverByteLimit = 10 * 1024 * 1024
    /// Scores this close count as equal when ordering results.
    static let nearEqual = 0.05

    /// `audibleStores`: the stores the series requests may ask; with none, they ask nothing.
    public init(providers: [any LookupProvider], http: any HTTPFetching, audibleStores: [AudibleStore] = []) {
        self.providers = providers
        self.http = http
        var seen: Set<AudibleStore> = []
        self.audibleStores = audibleStores.filter { seen.insert($0).inserted }
    }

    /// The standard set over the real network: of Open Library, Audible (in each of the
    /// configuration's stores) and the Library of Congress, the ones that are on.
    public static func standard(_ configuration: LookupConfiguration) -> LookupService {
        standard(configuration, http: URLSessionFetcher())
    }

    /// The same over `http`. A source that is off has no provider: nothing is ever
    /// asked of it. Audible with no store to ask counts as off.
    static func standard(_ configuration: LookupConfiguration, http: any HTTPFetching) -> LookupService {
        var providers: [any LookupProvider] = []
        for source in LookupSource.allCases where configuration.sources.contains(source) {
            switch source {
            case .openLibrary:
                providers.append(OpenLibraryProvider(http: http))
            case .audible:
                guard !configuration.audibleStores.isEmpty else { continue }
                providers.append(AudibleStoresProvider(http: http, stores: configuration.audibleStores))
            case .libraryOfCongress:
                providers.append(LibraryOfCongressProvider(http: http))
            case .gcd:
                providers.append(GCDProvider(http: http))
            case .metron:
                guard let token = configuration.metronToken, !token.isEmpty else { continue }
                providers.append(MetronProvider(http: http, token: token))
            }
        }
        return LookupService(
            providers: providers, http: http,
            audibleStores: configuration.sources.contains(.audible) ? configuration.audibleStores : [])
    }

    /// The sources this service has a provider for, in the order they are asked.
    public var sources: [LookupSource] {
        providers.map(\.source)
    }

    // MARK: Search

    /// Asks every provider at the same time and waits for all of them. Never throws: a
    /// source that fails is named in `failures` and the others' results are kept.
    /// `language`: the two-letter code results are preferred in; nil for no preference.
    /// When the calling task is cancelled the requests are cancelled too, and the sources
    /// cut short are not reported as failures.
    /// `sources`: the only sources to ask; nil for all of them. A source that is not
    /// named is sent nothing and is not in `searched`.
    /// `book`: the book the search is for; nil for none. With it, each result is judged
    /// against the book (`verdicts`), and among results that match equally well the
    /// book's own edition comes first and plainly different editions last.
    public func search(
        _ query: LookupQuery, preferAudio: Bool, language: String?, sources: Set<LookupSource>? = nil,
        book: LookupBookContext? = nil
    ) async -> LookupResults {
        guard !query.isEmpty else { return LookupResults() }
        // A comic is asked of the sources that know comics, and of the others only by
        // an ISBN, as a collected volume has; a book is asked of no source for comics.
        let asksBooks = query.comic == nil || !(query.isbn ?? "").isBlank
        let providers = providers.filter { provider in
            (sources?.contains(provider.source) ?? true)
                && (provider.source.isForComics ? query.comic != nil : asksBooks)
        }
        var results = LookupResults(searched: providers.map(\.source))
        guard !Task.isCancelled else { return results }

        let answers = await Self.askAll(providers, query)

        var found: [LookupCandidate] = []
        var seen: Set<String> = []
        for (provider, answer) in zip(providers, answers) {
            switch answer {
            case .success(let said):
                // Provider order; a second candidate with the same id is dropped.
                var kept = 0
                for candidate in said.candidates where seen.insert(candidate.id).inserted {
                    found.append(candidate)
                    kept += 1
                }
                results.found[provider.source, default: 0] += kept
                if let narrator = said.narratorNotFound { results.narratorNotFound[provider.source] = narrator }
            case .failure(let error):
                if error is CancellationError { continue }
                results.failures[provider.source] = error as? LookupError ?? .unreadable
            case nil:
                break
            }
        }
        if let book {
            for candidate in found {
                results.verdicts[candidate.id] = EditionMatch.verdict(candidate: candidate, book: book)
            }
        }
        results.candidates = Self.ranked(
            found, query: query, preferAudio: preferAudio, language: language, verdicts: results.verdicts)
        return results
    }

    /// One answer per provider, in provider order; nil for one that gave none.
    private struct Answer: Sendable {
        var index: Int
        var result: Result<LookupAnswer, any Error>
    }

    /// Asks every provider at once and waits for all of them.
    ///
    /// The answers are carried in a struct and gathered by position: carried as a tuple,
    /// an optimised build has returned every answer under the first position.
    static func askAll(
        _ providers: [any LookupProvider], _ query: LookupQuery
    ) async -> [Result<LookupAnswer, any Error>?] {
        var byIndex: [Int: Result<LookupAnswer, any Error>] = [:]
        await withTaskGroup(of: Answer.self) { group in
            for index in providers.indices {
                let provider = providers[index]
                let position = index
                group.addTask {
                    do {
                        return Answer(index: position, result: .success(try await provider.answer(to: query)))
                    } catch {
                        return Answer(index: position, result: .failure(error))
                    }
                }
            }
            for await answer in group { byIndex[answer.index] = answer.result }
        }
        return providers.indices.map { byIndex[$0] }
    }

    /// Best first. The query's own ASIN or ISBN leads; then by match score; among scores
    /// within `nearEqual` of each other the preferred kind of source comes first, and a
    /// result known to be in another language goes after the rest; ties keep their order.
    ///
    /// `verdicts`: for a search that is for a book, by candidate id. Among near-equal
    /// scores the book's own edition then comes before everything else, and a plainly
    /// different edition after everything else. A candidate with no verdict is unknown.
    static func ranked(
        _ candidates: [LookupCandidate], query: LookupQuery, preferAudio: Bool, language: String?,
        verdicts: [String: EditionVerdict] = [:]
    ) -> [LookupCandidate] {
        struct Entry {
            var candidate: LookupCandidate
            var index: Int
            /// 0 the book's own edition, 1 not known, 2 another edition.
            var editionRank: Int
            var score: Double
            var sourceRank: Int
            var otherLanguage: Bool
        }
        let preferred: LookupSource = preferAudio ? .audible : .openLibrary
        let wanted = language.flatMap(LookupText.languageCode)
        let askedASIN = query.asin?.nonBlank?.uppercased()
        let askedISBN = query.isbn.flatMap(LookupText.isbn)

        var exact: [Entry] = []
        var rest: [Entry] = []
        for (index, candidate) in candidates.enumerated() {
            let known = candidate.metadata.language.flatMap(LookupText.languageCode)
            let editionRank: Int
            switch verdicts[candidate.id] {
            case .sameEdition: editionRank = 0
            case .differentEdition: editionRank = 2
            case .unknown, nil: editionRank = 1
            }
            let entry = Entry(candidate: candidate, index: index, editionRank: editionRank,
                              score: score(candidate, query: query),
                              sourceRank: candidate.source == preferred ? 0 : 1,
                              otherLanguage: wanted != nil && known != nil && known != wanted)
            let sameASIN = askedASIN != nil && candidate.metadata.asin?.nonBlank?.uppercased() == askedASIN
            let sameISBN = askedISBN != nil && candidate.metadata.isbn.flatMap(LookupText.isbn) == askedISBN
            if sameASIN || sameISBN { exact.append(entry) } else { rest.append(entry) }
        }

        func byPreference(_ a: Entry, _ b: Entry) -> Bool {
            if a.editionRank != b.editionRank { return a.editionRank < b.editionRank }
            if a.sourceRank != b.sourceRank { return a.sourceRank < b.sourceRank }
            if a.otherLanguage != b.otherLanguage { return !a.otherLanguage }
            if a.score != b.score { return a.score > b.score }
            return a.index < b.index
        }

        rest.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        var ordered = exact.sorted(by: byPreference)
        // Bands of near-equal scores, each measured from its best member.
        var start = 0
        while start < rest.count {
            var end = start + 1
            while end < rest.count, rest[start].score - rest[end].score <= nearEqual { end += 1 }
            ordered += rest[start..<end].sorted(by: byPreference)
            start = end
        }
        return ordered.map(\.candidate)
    }

    /// The candidate's best match score: against any one of its authors or all of them,
    /// with or without its subtitle.
    static func score(_ candidate: LookupCandidate, query: LookupQuery) -> Double {
        let metadata = candidate.metadata
        var titles = [metadata.title]
        if let subtitle = metadata.subtitle?.nonBlank { titles.append("\(metadata.title) \(subtitle)") }
        var authors = metadata.authors
        if authors.count != 1 { authors.append(metadata.authors.joined(separator: " ")) }
        var best = 0.0
        for title in titles {
            for author in authors {
                best = max(best, LookupText.matchScore(title: title, author: author, query: query))
            }
        }
        return best
    }

    // MARK: Details

    /// Anything more the candidate's source can add. A candidate from a source with no
    /// provider here (one that is off) is returned unchanged, and nothing is asked.
    public func details(for candidate: LookupCandidate) async throws -> LookupCandidate {
        guard let provider = providers.first(where: { $0.source == candidate.source }) else { return candidate }
        return try await provider.details(for: candidate)
    }

    /// Whether this service asks the candidate's source at all.
    func asks(_ source: LookupSource) -> Bool {
        providers.contains { $0.source == source }
    }

    // MARK: Series

    /// The Audible series a book is in. Empty, and nothing is sent, when Audible is off.
    /// Each store is asked in turn until one answers with at least one series. A store
    /// that fails is passed over; when every store failed, the last one's error is thrown.
    ///
    /// A book with an ASIN is asked about by it. When no store knows that ASIN (it is
    /// an ebook's, or belongs to a store that is off) the book is searched for by its
    /// title and author instead, in the same stores. A store that knows the book and
    /// lists it in no series has answered: nothing is searched for then.
    /// The series Wikidata has by this name, with their books: asked by the name, and,
    /// when nothing goes by it, as the series of one of its books.
    public func wikidataSeries(named name: String, bookTitle: String?, author: String?) async throws -> [WikidataSeries] {
        let provider = WikidataSeriesProvider(http: http)
        let byName = try await provider.series(named: name, author: author)
        guard byName.isEmpty, let title = bookTitle, !title.isBlank else { return byName }
        try Task.checkCancellation()
        return try await provider.series(ofBookTitled: title, author: author)
    }

    public func audibleSeries(ofBookWithASIN asin: String?, title: String, author: String?) async throws -> [AudibleSeriesRef] {
        var answered = false
        var lastError: (any Error)?

        /// Asks each store in turn; returns the first answer that names a series.
        func ask(_ question: (AudibleSeriesProvider) async throws -> [AudibleSeriesRef]) async throws -> [AudibleSeriesRef] {
            for store in audibleStores {
                try Task.checkCancellation()
                do {
                    let found = try await question(AudibleSeriesProvider(http: http, store: store))
                    answered = true
                    if !found.isEmpty { return found }
                } catch let error as CancellationError {
                    throw error
                } catch {
                    lastError = error
                }
            }
            return []
        }

        var searches = true
        if let asin = asin.flatMap(AudibleProvider.asin) {
            var known = false
            let found = try await ask { provider in
                guard let series = try await provider.series(ofBookKnownAs: asin) else { return [] }
                known = true
                return series
            }
            if !found.isEmpty { return found }
            // Known and in no series, or nobody could say: the title is not tried.
            searches = !known && answered
        }
        if searches {
            let found = try await ask { try await $0.series(ofBookTitled: title, author: author) }
            if !found.isEmpty { return found }
        }
        if !answered, let lastError { throw lastError }
        return []
    }

    /// Every book of a series, asked of the series' own store. Empty, and nothing is
    /// sent, when Audible is off or that store is not one of the stores that are on.
    public func audibleSeriesList(_ series: AudibleSeriesRef) async throws -> AudibleSeriesList {
        guard audibleStores.contains(series.store) else {
            var ref = series
            ref.number = nil
            return AudibleSeriesList(ref: ref, editions: [])
        }
        return try await AudibleSeriesProvider(http: http, store: series.store).list(series)
    }

    // MARK: Cover

    /// Where a cover's address may redirect: the cover hosts, and the Internet Archive,
    /// which holds Open Library's covers.
    static let coverRedirectHosts: Set<String> = coverHosts.union(["archive.org"])

    /// Downloads the candidate's cover. Throws `.unreadable` when there is no cover, when
    /// its address is not `https` on one of the known cover hosts (no request is made), or
    /// when what arrives is not a JPEG or PNG of at most 10 MB; and, with no request
    /// made, when the candidate's source is one this service does not ask (it is off).
    public func cover(for candidate: LookupCandidate) async throws -> CoverImage {
        guard asks(candidate.source) else { throw LookupError.unreadable }
        return try await image(at: candidate.coverURL)
    }

    /// The same for the smaller picture a result's row shows: `thumbnailURL`, or the
    /// cover itself when the candidate has no smaller one.
    public func thumbnail(for candidate: LookupCandidate) async throws -> CoverImage {
        guard asks(candidate.source) else { throw LookupError.unreadable }
        return try await image(at: candidate.thumbnailURL ?? candidate.coverURL)
    }

    private func image(at url: URL?) async throws -> CoverImage {
        guard let url, Self.isCoverAddress(url) else { throw LookupError.unreadable }
        let answer = try await http.get(
            url, headers: ["User-Agent": LookupRequest.userAgent], maxBytes: Self.coverByteLimit,
            redirectHosts: Self.coverRedirectHosts)
        guard answer.status == 200 else { throw LookupError.refused(status: answer.status) }
        guard answer.data.count <= Self.coverByteLimit,
              let mime = CoverImage.sniffedMIME(answer.data), mime == "image/jpeg" || mime == "image/png"
        else { throw LookupError.unreadable }
        return CoverImage(data: answer.data, mime: mime)
    }

    static func isCoverAddress(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), coverHosts.contains(host),
              components.user == nil, components.password == nil,
              components.port == nil || components.port == 443
        else { return false }
        return true
    }
}

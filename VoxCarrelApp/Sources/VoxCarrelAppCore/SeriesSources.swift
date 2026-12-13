import Foundation
import VoxCarrelCore

/// Audible asked which series a library series is, and for its list: the books are
/// asked about one by one until two agree, as Check Series has always asked.
struct AudibleSeriesSource: SeriesListSource {
    let worker: LibraryWorker
    var source: SeriesSource { .audible }

    func find(_ query: SeriesQuery) async throws -> SeriesFinding {
        var answers: [SeriesAnswer] = []
        for book in query.books {
            try Task.checkCancellation()
            let refs = try await worker.audibleSeries(ofBookWithASIN: book.asin, title: book.title, author: book.author)
            answers.append(SeriesAnswer(refs: refs))
            if SeriesRows.agree(answers) { break }
        }
        let found = SeriesRows.tally(answers)
        if found.isEmpty { return .none }
        if let clear = SeriesRows.clearChoice(found), let one = found.first(where: { $0.ref == clear }) {
            return .one(Self.candidate(one))
        }
        return .several(found.map(Self.candidate))
    }

    func list(_ candidate: SeriesCandidate) async throws -> SeriesList {
        if let known = candidate.known { return known }
        return SeriesList(try await worker.audibleSeriesList(Self.ref(candidate)))
    }

    static func candidate(_ found: SeriesFound) -> SeriesCandidate {
        SeriesCandidate(
            source: .audible, id: found.ref.id, title: found.ref.title, store: found.ref.store, held: found.count,
            numbers: found.numbers)
    }

    /// The Audible series a candidate is; one with no store is taken to be in the first.
    static func ref(_ candidate: SeriesCandidate) -> AudibleSeriesRef {
        AudibleSeriesRef(id: candidate.id, title: candidate.title, number: nil, store: candidate.store ?? .us)
    }
}

/// Wikidata asked which series a library series is: by the library's name for it, and
/// failing that as the series of one of its books. Its books come with the answer.
struct WikidataSeriesSource: SeriesListSource {
    let worker: LibraryWorker
    var source: SeriesSource { .wikidata }

    func find(_ query: SeriesQuery) async throws -> SeriesFinding {
        let book = query.books.first
        let found = try await worker.wikidataSeries(named: query.name, bookTitle: book?.title, author: book?.author)
        if found.isEmpty { return .none }
        let author = WikidataSeriesProvider.key(book?.author ?? "")
        let byAuthor = found.filter { series in
            !author.isEmpty && series.books.contains { $0.authors.contains { WikidataSeriesProvider.key($0) == author } }
        }
        // One by the series' own author, or the only one there is: no question to ask.
        if let sure = byAuthor.count == 1 ? byAuthor.first : (found.count == 1 ? found.first : nil) {
            return .one(Self.candidate(SeriesRows.wikidataChoices([sure], titles: query.titles)[0]))
        }
        // Several it could be: the owner says which.
        let among = byAuthor.isEmpty ? found : byAuthor
        return .several(SeriesRows.wikidataChoices(among, titles: query.titles).map(Self.candidate))
    }

    func list(_ candidate: SeriesCandidate) async throws -> SeriesList {
        if let known = candidate.known { return known }
        // Asked again by its id, which Wikidata's search takes as it takes a name.
        let again = try await worker.wikidataSeries(named: candidate.id, bookTitle: nil, author: nil)
        guard let series = again.first(where: { $0.id == candidate.id }) else {
            return SeriesList(source: .wikidata, id: candidate.id, title: candidate.title, store: nil, editions: [], folds: true)
        }
        return SeriesList(series)
    }

    static func candidate(_ found: WikidataFound) -> SeriesCandidate {
        SeriesCandidate(
            source: .wikidata, id: found.series.id, title: found.series.title, about: found.series.about, held: found.held,
            known: SeriesList(found.series))
    }
}

/// Hardcover asked with the keys of the owner's link: they are fetched when it is asked,
/// renewed first if they are about to run out, and a link that has ended is a source
/// that needs linking again.
struct LinkedHardcoverSeriesSource: SeriesListSource {
    let transport: any AudibleTransport
    let session: @Sendable () async throws -> HardcoverSession
    var source: SeriesSource { .hardcover }

    func find(_ query: SeriesQuery) async throws -> SeriesFinding {
        try await HardcoverSeriesSource(session: session(), transport: transport).find(query)
    }

    func list(_ candidate: SeriesCandidate) async throws -> SeriesList {
        if let known = candidate.known { return known }
        return try await HardcoverSeriesSource(session: session(), transport: transport).list(candidate)
    }
}

extension SeriesRows {
    /// What a source is asked about a series: the books to ask about, in the order to
    /// ask, and the titles of every book the library has of it.
    static func query(named name: String, asking books: [SeriesCheckBook], of all: [SeriesCheckBook]) -> SeriesQuery {
        SeriesQuery(
            name: name, books: books.map { SeriesQueryBook(title: $0.title, author: $0.author, asin: $0.asin, isbn: $0.isbn) },
            titles: all.map(\.title))
    }
}

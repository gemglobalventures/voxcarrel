import Foundation

/// A book of a library series, as a source is asked about it.
public struct SeriesQueryBook: Equatable, Sendable {
    public var title: String
    /// The book's first author; nil when it has none.
    public var author: String?
    /// Its Audible ID, when it has one.
    public var asin: String?
    public var isbn: String?

    public init(title: String, author: String? = nil, asin: String? = nil, isbn: String? = nil) {
        self.title = title
        self.author = author
        self.asin = asin
        self.isbn = isbn
    }
}

/// What a source is asked when a series is checked: the library's name for the series,
/// and the books of it to ask about, in the order to ask.
public struct SeriesQuery: Equatable, Sendable {
    public var name: String
    public var books: [SeriesQueryBook]
    /// The titles of every book the library has of the series, asked about or not.
    public var titles: [String]

    public init(name: String, books: [SeriesQueryBook], titles: [String]? = nil) {
        self.name = name
        self.books = books
        self.titles = titles ?? books.map(\.title)
    }
}

/// A series a source has, that the library's series may be.
public struct SeriesCandidate: Equatable, Sendable {
    public var source: SeriesSource
    /// The source's own id and title for the series.
    public var id: String
    public var title: String
    /// What the source says the series is, in a few words.
    public var about: String?
    /// The Audible store an Audible series is in; nil for any other source.
    public var store: AudibleStore?
    /// How many of the library's books that were asked about are in it.
    public var held: Int
    /// The numbers those books have in it, as the source numbers them, in series order;
    /// nil for a book it gives no number. Empty when the source does not say.
    public var numbers: [String?]
    /// Its list, when finding it read the list already: nothing more is asked then.
    public var known: SeriesList?

    public init(
        source: SeriesSource, id: String, title: String, about: String? = nil, store: AudibleStore? = nil, held: Int = 0,
        numbers: [String?] = [], known: SeriesList? = nil
    ) {
        self.source = source
        self.id = id
        self.title = title
        self.about = about
        self.store = store
        self.held = held
        self.numbers = numbers
        self.known = known
    }

    /// What tells one candidate from another, across sources: an Audible series by its
    /// store and ID, any other by its source and ID.
    public var choiceId: String {
        if source == .audible, let store { return "\(store.rawValue):\(id)" }
        return "\(source.rawValue):\(id)"
    }
}

/// What a source found when asked which series a library series is.
public enum SeriesFinding: Equatable, Sendable {
    /// It knows no such series.
    case none
    /// The one it is, with no question to ask.
    case one(SeriesCandidate)
    /// Several it could be, the likeliest first: the owner says which.
    case several([SeriesCandidate])
}

/// A place that lists what books a series holds, and in what order.
public protocol SeriesListSource: Sendable {
    var source: SeriesSource { get }
    /// The series this library series is, as the source has it. Throws when the source
    /// could not be asked or its answer could not be read.
    func find(_ query: SeriesQuery) async throws -> SeriesFinding
    /// Every book of the series, in the source's order.
    func list(_ candidate: SeriesCandidate) async throws -> SeriesList
}

extension SeriesList {
    /// Wikidata's list of a series, as any source's: each book is one edition, known by
    /// Wikidata's id for it, and none is folded into another, since Wikidata lists a
    /// book once. A book Wikidata gives no number comes after those it numbers, in the
    /// order Wikidata's books are in: by first date, then by title.
    public init(_ series: WikidataSeries) {
        let editions = series.books.enumerated().map { index, book in
            SeriesEdition(
                id: book.id, title: book.title, number: book.number,
                sort: book.number.flatMap(SeriesNumber.value) ?? Double(1_000_000 + index), authors: book.authors,
                releaseDate: book.firstDate)
        }
        self.init(source: .wikidata, id: series.id, title: series.title, store: nil, editions: editions, folds: false)
    }
}

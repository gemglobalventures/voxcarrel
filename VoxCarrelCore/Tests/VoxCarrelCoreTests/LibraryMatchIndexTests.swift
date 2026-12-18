import Foundation
import Testing
@testable import VoxCarrelCore
import VoxCarrelFixtures

/// MI1–MI3: matching many sets of details against one reading of the library gives
/// what matching each against the library read afresh gave.
@Suite struct LibraryMatchIndexTests {
    typealias F = LibraryFixture

    /// The match as it was worked out before the index: every book read and compared.
    static func matchByReadingEveryBook(_ metadata: BookMetadata, books: [Book]) -> ExistingMatch? {
        func key(_ text: String?) -> String {
            (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        func earliest(_ books: [Book]) -> Book? {
            books.min { ($0.dateAdded, $0.id ?? .max) < ($1.dateAdded, $1.id ?? .max) }
        }
        let books = books.filter { !$0.needsAttention }
        let asin = key(metadata.asin)
        if !asin.isEmpty {
            let sameId = books.filter { book in
                key(book.asin) == asin
                    || book.externalCopies.contains { $0.kind == .audible && key($0.itemId) == asin }
            }
            if let match = earliest(sameId) { return ExistingMatch(book: match, strength: .audibleID) }
        }
        if let isbn = HardcoverMatching.isbn13(metadata.isbn) {
            let sameISBN = books.filter { book in
                HardcoverMatching.isbn13(book.isbn) == isbn
                    && (asin.isEmpty || key(book.asin).isEmpty || key(book.asin) == asin)
            }
            if sameISBN.count == 1, let match = sameISBN.first { return ExistingMatch(book: match, strength: .isbn) }
        }
        let title = TitleMatch.parts(metadata.title)
        guard !title.core.isEmpty else { return nil }
        let author = KnownNames.authorKey(metadata.authors.first ?? "")
        var sure: [Book] = []
        var possible: [Book] = []
        for book in books {
            if author.isEmpty {
                if TitleMatch.relation(title, TitleMatch.parts(book.title)) == .same { possible.append(book) }
                continue
            }
            guard KnownNames.authorKey(book.authors.first ?? "") == author else { continue }
            switch TitleMatch.relation(title, TitleMatch.parts(book.title)) {
            case .same: sure.append(book)
            case .sameUpToSubtitle: possible.append(book)
            case .different: break
            }
        }
        if let match = earliest(sure) { return ExistingMatch(book: match, strength: .sure) }
        return earliest(possible).map { ExistingMatch(book: $0, strength: .possible) }
    }

    static let titles = [
        "Slow Horses", "Slow Horses: A Novel", "slow horses (Unabridged)", "Slow Horses - Slough House 1",
        "Dead Lions", "Dead Lions: Slough House", "The Martian", "Martian", "The Martian: Classroom Edition",
        "Dune", "Dune: Deluxe Edition", "Dune Messiah", "Project Hail Mary", "  ", ":", "A: B: C", "A", "A: B",
    ]
    static let authors = ["Mick Herron", "herron, mick", "Andy Weir", "Frank Herbert", "", "  "]
    static let asins = [nil, "", "B01ABC", "b01abc ", "B02XYZ"]
    /// The same book's ISBN as ten digits and as thirteen, another, and none.
    static let isbns: [String?] = [nil, "0593135202", "9780593135204", "9780441172719", "not an isbn"]

    /// A made-up book from a seed, the same each run.
    static func book(_ n: Int, id: Int64) -> Book {
        var book = Book(
            metadata: BookMetadata(title: titles[n % titles.count], authors: [authors[(n / 3) % authors.count]]),
            folderPath: nil, needsAttention: n % 11 == 0, dateAdded: Date(timeIntervalSince1970: Double((n * 7) % 5) * 1000))
        book.id = id
        book.asin = asins[(n / 5) % asins.count]
        book.isbn = isbns[(n / 7) % isbns.count]
        if n % 4 == 0 { book.externalCopies = [ExternalCopy(kind: .audible, form: .audio, itemId: asins[(n / 2) % asins.count])] }
        return book
    }

    static func details(_ n: Int) -> BookMetadata {
        var metadata = BookMetadata(title: titles[(n * 5) % titles.count], authors: [authors[(n * 3) % authors.count]])
        if n % 6 == 0 { metadata.authors = [] }
        metadata.asin = asins[(n * 7) % asins.count]
        metadata.isbn = isbns[(n * 3) % isbns.count]
        return metadata
    }

    @Test func MI1_theIndexMatchesAsReadingEveryBookDid() {
        for size in [0, 1, 5, 40, 160] {
            let books = (0..<size).map { Self.book($0 * 13 + size, id: Int64($0 + 1)) }
            let index = LibraryMatchIndex(books: books.filter { !$0.needsAttention })
            for n in 0..<120 {
                let metadata = Self.details(n)
                let expected = Self.matchByReadingEveryBook(metadata, books: books)
                let found = index.match(for: metadata)
                #expect(found?.book.id == expected?.book.id && found?.strength == expected?.strength,
                        "library of \(size), details \(n): \(metadata.title) by \(metadata.authors)")
            }
        }
    }

    @Test func MI2_aBookTakenInLaterIsMatchedAsItNowIs() {
        var books = (0..<60).map { Self.book($0, id: Int64($0 + 1)) }
        let index = LibraryMatchIndex(books: books.filter { !$0.needsAttention })
        // Changed: retitled, flagged, given an Audible copy; and new ones stored.
        for n in [3, 8, 21, 33] {
            var changed = books[n]
            changed.title = Self.titles[(n + 4) % Self.titles.count]
            changed.needsAttention = n == 21
            if n == 33 { changed.externalCopies.append(ExternalCopy(kind: .audible, form: .audio, itemId: "B02XYZ")) }
            if n == 8 { changed.isbn = "9780441172719" }
            books[n] = changed
            index.update(changed)
        }
        for n in 60..<70 {
            let added = Self.book(n, id: Int64(n + 1))
            books.append(added)
            index.update(added)
        }
        for n in 0..<120 {
            let metadata = Self.details(n)
            let expected = Self.matchByReadingEveryBook(metadata, books: books)
            let found = index.match(for: metadata)
            #expect(found?.book.id == expected?.book.id && found?.strength == expected?.strength, "details \(n)")
        }
    }

    @Test func MI3_manyAtOnceAreEachAsOneAtATime() throws {
        let f = try F()
        for n in 0..<50 {
            var book = Self.book(n, id: 0)
            book.id = nil
            _ = try f.store.insert(book, files: [])
        }
        let list = (0..<80).map(Self.details)
        let together = try f.service.existingMatches(for: list)
        #expect(together.count == list.count)
        for (metadata, match) in zip(list, together) {
            let alone = try f.service.existingMatches(for: metadata)
            #expect(match?.book.id == alone?.book.id && match?.strength == alone?.strength)
        }
        #expect(try f.service.existingMatches(for: [BookMetadata]()).isEmpty)
    }
}

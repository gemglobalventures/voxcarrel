import Foundation

/// A book of this library, as far as matching it to one on Hardcover needs.
public struct HardcoverLocalBook: Equatable, Sendable {
    public var id: Int64
    public var title: String
    public var authors: [String]
    public var isbn: String?
    public var asin: String?

    public init(id: Int64, title: String, authors: [String], isbn: String?, asin: String?) {
        self.id = id
        self.title = title
        self.authors = authors
        self.isbn = isbn
        self.asin = asin
    }
}

/// Which book of this library a book on Hardcover is. A book is matched by a number
/// the two share (an ISBN or an Audible ID of one of its editions), and failing that
/// by its title together with an author's name, where that points at one book on
/// each side and no more. A title alone is never enough.
public enum HardcoverMatching {
    /// How a match was made.
    public enum Way: String, Sendable { case asin, isbn, titleAndAuthor }

    public struct Result: Equatable, Sendable {
        /// By the id of the book in this library.
        public var matches: [Int64: HardcoverOwnedBook] = [:]
        public var ways: [Int64: Way] = [:]
    }

    /// Letters and digits of a title, lower case, without what follows a colon or stands in brackets.
    static func key(ofTitle title: String) -> String {
        var text = title.lowercased()
        if let colon = text.firstIndex(of: ":") { text = String(text[..<colon]) }
        if let bracket = text.firstIndex(of: "(") { text = String(text[..<bracket]) }
        for article in ["the ", "a ", "an "] where text.hasPrefix(article) { text = String(text.dropFirst(article.count)) }
        return String(text.filter { $0.isLetter || $0.isNumber })
    }

    /// An author's family name, as the last word of the name: "Ann B. Author" and "Author, Ann" both give "author".
    static func familyName(_ name: String) -> String {
        let lowered = name.lowercased()
        let wanted = lowered.contains(",") ? String(lowered.split(separator: ",").first ?? "") : lowered
        let words = wanted.split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "-" })
        return String((lowered.contains(",") ? words.first : words.last) ?? "").filter(\.isLetter)
    }

    /// An ISBN as thirteen digits: a ten-digit one is given its 978 and a new check digit. Nil when it is neither.
    public static func isbn13(_ text: String?) -> String? {
        guard let text else { return nil }
        let kept = text.uppercased().filter { $0.isNumber || $0 == "X" }
        if kept.count == 13, kept.allSatisfy(\.isNumber) { return kept }
        guard kept.count == 10 else { return nil }
        let body = "978" + kept.prefix(9)
        guard body.allSatisfy(\.isNumber) else { return nil }
        let sum = body.enumerated().reduce(0) { $0 + (Int(String($1.element)) ?? 0) * ($1.offset % 2 == 0 ? 1 : 3) }
        return body + String((10 - sum % 10) % 10)
    }

    static func asin(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespaces).uppercased(), text.count == 10,
              text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { return nil }
        return text
    }

    public static func match(local: [HardcoverLocalBook], hardcover: [HardcoverOwnedBook]) -> Result {
        var result = Result()
        var taken = Set<Int>()
        func take(_ book: HardcoverLocalBook, _ found: HardcoverOwnedBook, _ way: Way) {
            guard result.matches[book.id] == nil, taken.insert(found.id).inserted else { return }
            result.matches[book.id] = found
            result.ways[book.id] = way
        }
        // The numbers each book on Hardcover is known by: those of its chosen edition and of the one being read.
        var byASIN: [String: HardcoverOwnedBook] = [:]
        var byISBN: [String: HardcoverOwnedBook] = [:]
        for book in hardcover {
            for edition in [book.edition, book.read?.edition].compactMap({ $0 }) {
                if let asin = asin(edition.asin), byASIN[asin] == nil { byASIN[asin] = book }
                for number in [isbn13(edition.isbn13), isbn13(edition.isbn10)].compactMap({ $0 }) where byISBN[number] == nil {
                    byISBN[number] = book
                }
            }
        }
        let ordered = local.sorted { $0.id < $1.id }
        for book in ordered {
            if let asin = asin(book.asin), let found = byASIN[asin] { take(book, found, .asin) }
        }
        for book in ordered {
            // A book's own number may be either kind: an Audible ID is kept apart, but an ISBN field may hold a ten-digit one.
            if let number = isbn13(book.isbn), let found = byISBN[number] { take(book, found, .isbn) }
        }
        // A title and an author's name, where one book here and one there have them and no other does.
        func keys(title: String, authors: [String]) -> [String] {
            let name = key(ofTitle: title)
            guard !name.isEmpty else { return [] }
            return Array(Set(authors.map(familyName).filter { !$0.isEmpty })).map { name + "|" + $0 }
        }
        var here: [String: [HardcoverLocalBook]] = [:]
        for book in ordered where result.matches[book.id] == nil {
            for key in keys(title: book.title, authors: book.authors) { here[key, default: []].append(book) }
        }
        var there: [String: [HardcoverOwnedBook]] = [:]
        for book in hardcover where !taken.contains(book.id) {
            for key in keys(title: book.title, authors: book.authors) { there[key, default: []].append(book) }
        }
        for key in here.keys.sorted() {
            guard let mine = here[key], mine.count == 1, let theirs = there[key], theirs.count == 1 else { continue }
            take(mine[0], theirs[0], .titleAndAuthor)
        }
        return result
    }
}

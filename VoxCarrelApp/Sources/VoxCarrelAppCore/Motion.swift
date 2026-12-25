import Foundation
import VoxCarrelCore

/// A change of which books are listed, or of their order.
public struct ItemsMove: Equatable, Sendable {
    /// One more with each change.
    public var count = 0
    /// Whether the list is the one it was: its books are then seen to move. Another
    /// list chosen in the sidebar is simply shown.
    public var staysInList = false
}

/// The books an import brought in that are now shown.
public struct LandedBooks: Equatable, Sendable {
    /// One more with each import that brought any.
    public var count = 0
    public var ids: Set<Int64> = []
}

/// The covers shown while an import runs: the last few books done with, as they would
/// stand on a shelf.
public struct ImportShow: Equatable, Sendable {
    public struct Book: Equatable, Sendable {
        public var title: String
        public var authors: [String]
        public var cover: Data?

        public init(title: String, authors: [String], cover: Data?) {
            self.title = title
            self.authors = authors
            self.cover = cover
        }

        public var initials: String { PlaceholderCover.initials(for: title) }
        public var hue: Double { PlaceholderCover.hue(for: title) }
        public var wording: PlaceholderCover.Wording { PlaceholderCover.wording(title: title, authors: authors) }
    }

    /// A book on the shelf; its id is its place in the import.
    public struct Standing: Equatable, Identifiable, Sendable {
        public var id: Int
        public var book: Book
    }

    /// How many books the shelf has room for.
    public static let shelfLength = 7

    private let books: [Book]
    public private(set) var done = 0

    public init(books: [Book]) {
        self.books = books
    }

    /// The books an import was given, each with the cover its review showed.
    init(items: [ImportItem], entries: [ImportReview.Entry]) {
        var covers: [URL: Data] = [:]
        for entry in entries {
            if let cover = entry.cover, let file = entry.candidate.files.first?.url { covers[file] = cover.data }
        }
        books = items.map { item in
            var cover = item.candidate.files.lazy.compactMap { covers[$0.url] }.first
            if case .set(let chosen) = item.cover { cover = chosen.data }
            return Book(title: item.candidate.metadata.title, authors: item.candidate.metadata.authors, cover: cover)
        }
    }

    public var total: Int { books.count }
    public var fraction: Double { books.isEmpty ? 0 : Double(done) / Double(books.count) }

    /// The last books done with, the newest last.
    public var shelf: [Standing] {
        (max(0, done - Self.shelfLength)..<done).map { Standing(id: $0, book: books[$0]) }
    }

    /// Counts can arrive out of order: a lower one is an older one.
    public mutating func advance(to count: Int) {
        done = min(max(done, count), books.count)
    }

    /// The same import, whatever its covers: comparing the pictures themselves would be slow.
    public static func == (a: ImportShow, b: ImportShow) -> Bool {
        a.done == b.done && a.books.count == b.books.count
    }
}

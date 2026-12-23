import Foundation

/// Which forms of a book a shelf asks for.
public enum ShelfFormat: String, Codable, Sendable, CaseIterable {
    case audiobook, ebook, both
    /// A comic. A comic is not an ebook to a shelf, though its files are filed as one's.
    case comic
}

/// What a smart shelf asks of a book's value for one of the owner's own fields. Each
/// reads the value as it is kept, so the field's kind need not be known to answer.
public enum CustomTest: Codable, Equatable, Hashable, Sendable {
    /// Whether the book has any value for the field.
    case hasValue(Bool)
    /// The text, one of the names, or the series' name contains this, whatever the case.
    case contains(String)
    /// The text is exactly this, whatever the case: one of a field's fixed list.
    case isExactly(String)
    case atLeast(Double)
    case atMost(Double)
    /// Rated this many stars or more; the value is kept in half-stars.
    case starsAtLeast(Double)
    case saysYes(Bool)
    /// This day or later, as "2026-03-14".
    case dayFrom(String)
    /// This day or earlier.
    case dayUpTo(String)

    /// Whether what is kept for a book meets the test; nil is a book with no value.
    public func isMet(by stored: JSONValue?) -> Bool {
        func fold(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespaces).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }
        var texts: [String] {
            switch stored {
            case .string(let text): [text]
            case .array(let items): items.compactMap { if case .string(let name) = $0 { name } else { nil } }
            case .object(let object): if case .string(let name)? = object["name"] { [name] } else { [] }
            default: []
            }
        }
        var number: Double? { if case .number(let number) = stored { number } else { nil } }
        var day: String? { if case .string(let text) = stored, CustomValue.isDay(text) { text } else { nil } }
        switch self {
        case .hasValue(let wanted):
            let has = stored != nil && stored != .null
            return has == wanted
        case .contains(let wanted):
            let key = fold(wanted)
            return !key.isEmpty && texts.contains { fold($0).contains(key) }
        case .isExactly(let wanted):
            let key = fold(wanted)
            return !key.isEmpty && texts.contains { fold($0) == key }
        case .atLeast(let least): return number.map { $0 >= least } ?? false
        case .atMost(let most): return number.map { $0 <= most } ?? false
        case .starsAtLeast(let stars): return number.map { $0 / 2 >= stars } ?? false
        case .saysYes(let wanted): if case .bool(let said) = stored { return said == wanted } else { return false }
        case .dayFrom(let from): return CustomValue.isDay(from) && (day.map { $0 >= from } ?? false)
        case .dayUpTo(let upTo): return CustomValue.isDay(upTo) && (day.map { $0 <= upTo } ?? false)
        }
    }
}

/// One thing a smart shelf asks of a book.
public enum ShelfCondition: Codable, Equatable, Hashable, Sendable {
    case format(ShelfFormat)
    case status(ReadStatus)
    case genre(String)
    case genreGroup(GenreGroup)
    case author(String)
    case narrator(String)
    case series(String)
    case tag(String)
    /// Rated this many stars or more.
    case ratingAtLeast(Int)
    case unrated
    case shorterThan(hours: Double)
    case longerThan(hours: Double)
    /// Of fewer pages than this, by the book's page count.
    case fewerPagesThan(Int)
    case morePagesThan(Int)
    /// Published in this year or later.
    case yearFrom(Int)
    /// Published in this year or earlier.
    case yearTo(Int)
    case addedWithin(days: Int)
    case onAudible(Bool)
    /// Whether the book is in a series at all.
    case inASeries(Bool)
    /// Something asked of the book's value for one of the owner's own fields, by the
    /// field's id. A field that is no longer there is met by no book.
    case custom(field: Int64, test: CustomTest)
    /// Whether the book has a description: one of only spaces is none.
    case hasDescription(Bool)
    /// Met exactly when the condition inside is not: "genre is not Horror". A book with
    /// no genre at all is not Horror. A version before 1.2 cannot read it, and lists the
    /// shelf as holding nothing.
    indirect case not(ShelfCondition)
}

/// Something a shelf's rules call by its name, and the name it was given instead.
enum ShelfRename {
    case genre(from: String, to: String)
    case author(from: String, to: String)
    case narrator(from: String, to: String)
}

/// A shelf's rule as it was stored before an operation and after it. Undo puts the first
/// back where the second still stands; a shelf changed since keeps its change, and only
/// what the operation wrote in it goes back.
struct ShelfRuleChange: Codable, Equatable, Sendable {
    var shelfId: Int64
    var before: String
    var after: String

    var undone: ShelfRuleChange { .init(shelfId: shelfId, before: after, after: before) }
}

/// A saved set of conditions. The books on it are worked out when it is looked at.
public struct SmartShelf: Codable, Equatable, Identifiable, Sendable {
    public var id: Int64?
    public var name: String
    /// True when a book must meet every condition; false when any one will do.
    public var matchesAll: Bool
    public var conditions: [ShelfCondition]
    /// True when its rule was made by a later version and cannot be read here: it is
    /// shown with no conditions and holds nothing, and is not saved over.
    public var isUnreadable = false

    private enum CodingKeys: String, CodingKey { case id, name, matchesAll, conditions }

    public init(id: Int64? = nil, name: String, matchesAll: Bool = true, conditions: [ShelfCondition]) {
        self.id = id
        self.name = name
        self.matchesAll = matchesAll
        self.conditions = conditions
    }

    /// True when one of its conditions is turned round ("is not"), so that a book that
    /// is new or not yet tagged can be on it.
    public var hasNegatedRule: Bool {
        conditions.contains { if case .not = $0 { true } else { false } }
    }

    /// The shelves a library begins with. They can be changed and deleted like any other.
    public static let starters: [SmartShelf] = [
        SmartShelf(name: "Short Listens", conditions: [.format(.audiobook), .status(.unread), .shorterThan(hours: 6)]),
        SmartShelf(name: "Recently Added", conditions: [.addedWithin(days: 30)]),
        SmartShelf(name: "Finished, Not Rated", conditions: [.status(.finished), .unrated]),
    ]
}

/// A book as a shelf's conditions see it.
public struct ShelfBook: Sendable {
    public var book: Book
    /// The book has an audio file, or is owned elsewhere as an audiobook.
    public var hasAudio: Bool
    /// The book has an ebook file, or is owned elsewhere as an ebook.
    public var hasEbook: Bool
    /// The groups its genres belong to.
    public var genreGroups: Set<GenreGroup>
    /// The book is a comic: all it has to read is comics' archives.
    public var isComic: Bool
    /// The ids of the owner's own fields the library has now; nil when that was not asked.
    /// A condition on a field that is not among them is met by no book.
    public var fields: Set<Int64>?

    public init(
        book: Book, hasAudio: Bool, hasEbook: Bool, genreGroups: Set<GenreGroup>, isComic: Bool = false, fields: Set<Int64>? = nil
    ) {
        self.isComic = isComic
        self.fields = fields
        self.book = book
        self.hasAudio = hasAudio
        self.hasEbook = hasEbook
        self.genreGroups = genreGroups
    }
}

extension ShelfCondition {
    /// Whether a book meets this condition. Names are compared without regard to
    /// case or to spaces at the ends. A book with no stated length is neither shorter
    /// nor longer than anything, one with no page count has neither fewer pages nor more, and one with no year is in no span of years.
    public func isMet(by item: ShelfBook, now: Date) -> Bool {
        let book = item.book
        func has(_ names: [String], _ wanted: String) -> Bool {
            let key = wanted.trimmingCharacters(in: .whitespaces).lowercased()
            return !key.isEmpty && names.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == key }
        }
        switch self {
        case .format(.audiobook): return item.hasAudio
        case .format(.ebook): return item.hasEbook && !item.isComic
        case .format(.both): return item.hasAudio && item.hasEbook
        case .format(.comic): return item.isComic
        case .status(let status): return book.readStatus == status
        case .genre(let name):
            let wanted = name.trimmingCharacters(in: .whitespaces)
            return !wanted.isEmpty && book.genres.contains { GenreName.same($0.trimmingCharacters(in: .whitespaces), wanted) }
        case .genreGroup(let group): return item.genreGroups.contains(group)
        case .author(let name): return has(book.authors, name)
        case .narrator(let name): return has(book.narrators, name)
        case .series(let name): return SeriesName.same(book.series, name)
        case .tag(let name): return has(book.tags, name)
        case .ratingAtLeast(let stars): return book.rating >= max(1, stars)
        case .unrated: return book.rating <= 0
        case .shorterThan(let hours):
            guard let seconds = book.durationSeconds, seconds > 0 else { return false }
            return seconds < hours * 3600
        case .longerThan(let hours):
            guard let seconds = book.durationSeconds, seconds > 0 else { return false }
            return seconds > hours * 3600
        case .fewerPagesThan(let pages):
            guard let count = book.pageCount, count > 0 else { return false }
            return count < pages
        case .morePagesThan(let pages):
            guard let count = book.pageCount, count > 0 else { return false }
            return count > pages
        case .yearFrom(let year): return book.year.map { $0 >= year } ?? false
        case .yearTo(let year): return book.year.map { $0 <= year } ?? false
        case .addedWithin(let days):
            return book.dateAdded >= now.addingTimeInterval(-Double(max(0, days)) * 86_400)
        case .onAudible(let wanted): return book.externalCopies.contains { $0.kind == .audible } == wanted
        case .inASeries(let wanted):
            return !(book.series ?? "").trimmingCharacters(in: .whitespaces).isEmpty == wanted
        case .custom(let field, let test):
            if let fields = item.fields, !fields.contains(field) { return false }
            return test.isMet(by: book.customValues[String(field)])
        case .hasDescription(let wanted):
            return !(book.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == wanted
        case .not(let inner):
            // A rule on a field that is gone is met by no book, turned round or not:
            // deleting a field never widens a shelf to the whole library.
            return !inner.namesGoneField(for: item) && !inner.isMet(by: item, now: now)
        }
    }

    /// The condition after a genre or a person was given another name: one that names them,
    /// turned round or not, names them as they are called now.
    func following(_ rename: ShelfRename) -> ShelfCondition {
        switch (self, rename) {
        case (.genre(let name), .genre(let from, let to)) where GenreName.same(name.trimmingCharacters(in: .whitespaces), from):
            return .genre(to)
        case (.author(let name), .author(let from, let to)) where LibraryService.samePerson(name, from): return .author(to)
        case (.narrator(let name), .narrator(let from, let to)) where LibraryService.samePerson(name, from): return .narrator(to)
        case (.not(let inner), _): return .not(inner.following(rename))
        default: return self
        }
    }

    /// Whether the condition, or one inside it, is on a field the library no longer has.
    private func namesGoneField(for item: ShelfBook) -> Bool {
        switch self {
        case .custom(let field, _): if let fields = item.fields { !fields.contains(field) } else { false }
        case .not(let inner): inner.namesGoneField(for: item)
        default: false
        }
    }
}

extension SmartShelf {
    /// Whether a book belongs on the shelf. A shelf with no conditions holds nothing:
    /// it has not said what it wants.
    public func holds(_ item: ShelfBook, now: Date) -> Bool {
        guard !conditions.isEmpty else { return false }
        return matchesAll
            ? conditions.allSatisfy { $0.isMet(by: item, now: now) }
            : conditions.contains { $0.isMet(by: item, now: now) }
    }
}

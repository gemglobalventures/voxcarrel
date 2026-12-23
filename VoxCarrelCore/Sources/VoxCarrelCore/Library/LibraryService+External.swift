import Foundation

/// How sure it is that a library book is the one some details describe.
public enum MatchStrength: Equatable, Sendable {
    /// The same Audible ID.
    case audibleID
    /// The same ISBN, a ten-digit one and its thirteen-digit form counting as the same.
    case isbn
    /// The same first author and the same title, edition words aside.
    case sure
    /// Worth asking about, and never to be joined without asking.
    case possible
}

/// A library book that some details most likely describe.
public struct ExistingMatch: Equatable, Sendable {
    public var book: Book
    public var strength: MatchStrength

    public init(book: Book, strength: MatchStrength) {
        self.book = book
        self.strength = strength
    }
}

extension LibraryService {
    /// Adds a book that is owned elsewhere and has no files here.
    ///
    /// When the library already has the book (`existingMatch(for:)`: the same Audible ID,
    /// else the same title and first author; a possible match is not enough) that book is given the copy instead and
    /// nothing else about it changes: its details, cover and files are left alone, and no
    /// file is opened. Its `asin` is filled in from an Audible copy only when it had none
    /// (and, when it has files, is then listed among its `appOnlyFields`). A book that
    /// already has such a copy gets no second one: `.alreadyMarked`.
    ///
    /// Otherwise a book is added with the details as given (`durationSeconds` and
    /// `pageCount` included), no files and no folder, and `cover` is stored for it. For
    /// an Audible copy with an item ID, that ID is the book's `asin`.
    ///
    /// Not an undoable operation, and the one recorded is left as it is: removing the
    /// entry is the way back.
    ///
    /// - Throws: `LibraryError.invalidDetails` when the title is blank or the copy's form
    ///   is not audio or ebook. Nothing has changed then.
    public func addExternalBook(
        metadata: BookMetadata, cover: CoverImage?, copy: ExternalCopy
    ) throws -> ExternalBookOutcome {
        // X1
        guard !metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LibraryError.invalidDetails("A book needs a title")
        }
        let copy = try Self.checked(copy)

        // The copy's own ID is the book's Audible ID, whatever the details say.
        var metadata = metadata
        if let asin = Self.audibleId(of: [copy]) { metadata.asin = asin }

        // X3
        if let match = try existingMatch(for: metadata), let id = match.id {
            var wasMarked = false
            try store.modifyBook(id: id) { book, fileCount in
                wasMarked = Self.give(copy, to: &book)
                Self.fillASIN(of: &book, hasFiles: fileCount > 0)
            }
            return wasMarked ? .alreadyMarked(bookId: id) : .markedExisting(bookId: id)
        }

        // X2. A book with no files has nothing "in the app only" (X7), is never filed
        // and so is never flagged for what filing would need.
        var book = Book(metadata: metadata, folderPath: nil, needsAttention: false)
        book.externalCopies = [copy]
        let added = try store.insert(book, files: [])
        guard let id = added.id else { throw LibraryError.invalidDetails("The book could not be added") }
        // The book is in the library; a cover that cannot be stored does not undo that.
        if let cover { try? covers.set(cover, for: id) }
        return .added(bookId: id)
    }

    /// Replaces a book's external copies. Repeats in the list are dropped.
    ///
    /// Only the database changes: no file is opened, moved or written. A book whose
    /// `asin` is empty takes the item ID of its first Audible copy that has one.
    ///
    /// Not an undoable operation, and the one recorded is left as it is.
    ///
    /// - Throws: `LibraryError.bookNotFound` for an unknown id;
    ///   `LibraryError.wouldLeaveNothing` when the book has no files and the list is
    ///   empty; `LibraryError.invalidDetails` when a copy's form is not audio or ebook.
    ///   Nothing has changed then.
    public func setExternalCopies(_ copies: [ExternalCopy], for bookId: Int64) throws {
        let copies = try copies.map(Self.checked)
        try store.modifyBook(id: bookId) { book, fileCount in
            // X4
            guard !copies.isEmpty || fileCount > 0 else { throw LibraryError.wouldLeaveNothing }
            book.externalCopies = copies
            Self.fillASIN(of: &book, hasFiles: fileCount > 0)
        }
    }

    /// Says that these books are held in a place, as the copy describes: how, since
    /// when, and until when for a loan. A book that already has a copy of that place and
    /// form has it replaced by this one, keeping the item ID and store it had when this
    /// one names none. The copy is marked as known now unless it says when it was known.
    ///
    /// Only the catalogue changes: no file is opened, moved or written. Not an undoable
    /// operation; `release` is the way back. Ids that are not in the library are passed over.
    ///
    /// - Throws: `LibraryError.invalidDetails` when the copy's form is not audio or
    ///   ebook, when a place of the kind `.other` has no name, or when a loan ends
    ///   before it began. Nothing has changed then.
    public func hold(_ copy: ExternalCopy, for bookIds: [Int64], now: Date = Date()) throws {
        var copy = try Self.checked(copy)
        copy.placeName = copy.kind == .other ? copy.placeName?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        guard copy.kind != .other || !(copy.placeName ?? "").isEmpty else {
            throw LibraryError.invalidDetails("Say where the book is held")
        }
        if let since = copy.since, let until = copy.until, until < since {
            throw LibraryError.invalidDetails("A loan cannot end before it began")
        }
        copy.asOf = copy.asOf ?? now
        for id in bookIds {
            guard try store.book(id: id) != nil else { continue }
            try store.modifyBook(id: id) { book, fileCount in
                var copies = book.externalCopies
                var mine = copy
                if let index = copies.firstIndex(where: { $0.identity == copy.identity }) {
                    mine.itemId = mine.itemId ?? copies[index].itemId
                    mine.store = mine.store ?? copies[index].store
                    copies[index] = mine
                } else {
                    copies.append(mine)
                }
                book.externalCopies = copies
                Self.fillASIN(of: &book, hasFiles: fileCount > 0)
            }
        }
    }

    /// Says that a book is no longer held in a place: the copy with that `identity` goes.
    ///
    /// - Throws: `LibraryError.bookNotFound` for an unknown id;
    ///   `LibraryError.wouldLeaveNothing` when the book has no files and that was the
    ///   only place it is held. Nothing has changed then.
    public func release(copyWithIdentity identity: String, ofBook bookId: Int64) throws {
        try store.modifyBook(id: bookId) { book, fileCount in
            let left = book.externalCopies.filter { $0.identity != identity }
            guard left.count != book.externalCopies.count else { return }
            guard !left.isEmpty || fileCount > 0 else { throw LibraryError.wouldLeaveNothing }
            book.externalCopies = left
        }
    }

    /// The library book a set of details most likely is, and how sure that is.
    ///
    /// - `.audibleID`: a book with the same Audible ID. The ID is the details' ASIN,
    ///   compared ignoring case and surrounding spaces with each book's own ASIN and
    ///   with the item IDs of its Audible copies.
    /// - `.isbn`: failing that, the one book with the same ISBN, a ten-digit ISBN and its
    ///   thirteen-digit form counting as the same (`HardcoverMatching.isbn13`). When two
    ///   books share the ISBN none is matched this way. A book whose ASIN differs from the
    ///   details' ASIN (both being set) is never matched this way, nor counted as sharing.
    /// - `.sure`: failing that, a book with the same first author
    ///   (`KnownNames.authorKey`) and the same title, edition words aside
    ///   (`TitleMatch.relation` is `.same`).
    /// - `.possible`: failing that, a book with the same first author whose title is the
    ///   same up to a subtitle; or, when the details name no author, a book with the
    ///   same title.
    ///
    /// Nil when there is none. Of several matches of one strength the earliest added is
    /// returned. Books flagged as needing attention are never matched. Different first
    /// authors never match without an Audible ID.
    public func existingMatches(for metadata: BookMetadata) throws -> ExistingMatch? {
        try matchIndex().match(for: metadata)
    }

    /// `existingMatches(for:)` for many sets of details at once, in their order. The
    /// library is read once for all of them, not once for each.
    public func existingMatches(for list: [BookMetadata]) throws -> [ExistingMatch?] {
        guard !list.isEmpty else { return [] }
        let index = try matchIndex()
        return list.map { index.match(for: $0) }
    }

    /// The books `existingMatches(for:)` matches against, read now.
    func matchIndex() throws -> LibraryMatchIndex {
        LibraryMatchIndex(books: try store.books(needsAttention: false))
    }

    /// The library book a set of details is, when that is sure enough to join it without
    /// asking: `existingMatches(for:)` when its strength is `.audibleID`, `.isbn` or `.sure`. A
    /// possible match is none.
    public func existingMatch(for metadata: BookMetadata) throws -> Book? {
        guard let match = try existingMatches(for: metadata), match.strength != .possible else { return nil }
        return match.book
    }

    /// `existingMatch(for:)` against an index read once for many sets of details.
    func existingMatch(for metadata: BookMetadata, in index: LibraryMatchIndex) -> Book? {
        guard let match = index.match(for: metadata), match.strength != .possible else { return nil }
        return match.book
    }

    // MARK: Helpers

    /// The copy as it is stored: its store and item ID without surrounding spaces, and
    /// nil when nothing is left. Throws when its form is not one a copy can have.
    private static func checked(_ copy: ExternalCopy) throws -> ExternalCopy {
        guard copy.form == .audio || copy.form == .ebook else {
            throw LibraryError.invalidDetails("A book owned elsewhere is an audiobook or an ebook")
        }
        func tidy(_ text: String?) -> String? {
            let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        var copy = copy
        copy.store = tidy(copy.store)
        copy.itemId = tidy(copy.itemId)
        return copy
    }

    /// The item ID of the first Audible copy that has one.
    private static func audibleId(of copies: [ExternalCopy]) -> String? {
        copies.lazy.filter { $0.kind == .audible }.compactMap(\.itemId).first
    }

    /// Gives a book a copy. A book that already has one of that kind in that form keeps
    /// it, and only what that one lacks (its item ID, its store) is filled in from
    /// `copy`: an item ID it already has is never replaced, and no second copy of the
    /// same thing is added.
    /// - Returns: True when the book already had such a copy.
    @discardableResult
    static func give(_ copy: ExternalCopy, to book: inout Book) -> Bool {
        var copies = book.externalCopies
        guard let index = copies.firstIndex(where: { $0.identity == copy.identity }) else {
            book.externalCopies.append(copy)
            return false
        }
        if copies[index].itemId == nil {
            // An Audible ID the book already has is the one its copy means.
            let own = (book.asin ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            copies[index].itemId = copy.kind == .audible && !own.isEmpty ? own : copy.itemId
        }
        if copies[index].store == nil { copies[index].store = copy.store }
        book.externalCopies = copies
        return true
    }

    /// Keeps `asin` in step with the Audible copy: a book without an ASIN takes the
    /// copy's item ID. An ASIN the book already has is left alone (its files carry it).
    ///
    /// No file is opened for this, so for a book with files the ASIN it takes is in
    /// the app only until its tags are next written: it is listed as such.
    static func fillASIN(of book: inout Book, hasFiles: Bool) {
        let current = (book.asin ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard current.isEmpty, let asin = audibleId(of: book.externalCopies) else { return }
        book.asin = asin
        if hasFiles, !book.appOnlyFields.contains(.asin) {
            let fields = Set(book.appOnlyFields + [.asin])
            book.appOnlyFields = MetadataField.allCases.filter(fields.contains)
        }
    }
}

/// The books of a library arranged for `LibraryService.existingMatches(for:)`, so that
/// many sets of details can be matched against one reading of the library instead of
/// a reading for each. Built from the books not flagged as needing attention. A book
/// stored or changed after it was built is taken in with `update(_:)`; otherwise the
/// index does not see it.
final class LibraryMatchIndex {
    /// Each book's title as compared, with the key of its first author.
    private struct Titled {
        var book: Book
        var author: String
        var title: TitleMatch.Parts
    }

    /// Books by their ASIN and by the item IDs of their Audible copies.
    private var byAudibleId: [String: [Book]] = [:]
    private var byISBN: [String: [Book]] = [:]
    /// Books by the core of their title.
    private var byCore: [String: [Titled]] = [:]
    /// Books by the core of what stands before their subtitle.
    private var byHead: [String: [Titled]] = [:]
    /// Each book as it was taken in, by its id.
    private var held: [Int64: Book] = [:]

    init(books: [Book]) {
        for book in books { add(book) }
    }

    /// Takes in a book as it now is, in place of what the index had of it. A book
    /// flagged as needing attention is left out, as it is from a fresh reading.
    func update(_ book: Book) {
        if let id = book.id, let old = held.removeValue(forKey: id) { remove(old) }
        guard !book.needsAttention else { return }
        add(book)
    }

    private static func key(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func earliest(_ books: [Book]) -> Book? {
        books.min { ($0.dateAdded, $0.id ?? .max) < ($1.dateAdded, $1.id ?? .max) }
    }

    /// A book's ASIN and the item IDs of its Audible copies, each once.
    private static func audibleIds(of book: Book) -> Set<String> {
        var keys: Set<String> = []
        let own = key(book.asin)
        if !own.isEmpty { keys.insert(own) }
        for copy in book.externalCopies where copy.kind == .audible {
            let id = key(copy.itemId)
            if !id.isEmpty { keys.insert(id) }
        }
        return keys
    }

    private func add(_ book: Book) {
        if let id = book.id { held[id] = book }
        for key in Self.audibleIds(of: book) { byAudibleId[key, default: []].append(book) }
        if let isbn = HardcoverMatching.isbn13(book.isbn) { byISBN[isbn, default: []].append(book) }
        let entry = Titled(
            book: book, author: KnownNames.authorKey(book.authors.first ?? ""), title: TitleMatch.parts(book.title))
        // A title with nothing to compare is never the same as another.
        guard !entry.title.core.isEmpty else { return }
        byCore[entry.title.core, default: []].append(entry)
        if let head = entry.title.head { byHead[head, default: []].append(entry) }
    }

    private func remove(_ book: Book) {
        guard let id = book.id else { return }
        for key in Self.audibleIds(of: book) { byAudibleId[key]?.removeAll { $0.id == id } }
        if let isbn = HardcoverMatching.isbn13(book.isbn) { byISBN[isbn]?.removeAll { $0.id == id } }
        let title = TitleMatch.parts(book.title)
        byCore[title.core]?.removeAll { $0.book.id == id }
        if let head = title.head { byHead[head]?.removeAll { $0.book.id == id } }
    }

    /// The books with the same first author and the same title, edition words aside: the
    /// `.sure` matches of `match(for:)`, all of them.
    func sameAuthorAndTitle(as metadata: BookMetadata) -> [Book] {
        let title = TitleMatch.parts(metadata.title)
        let author = KnownNames.authorKey(metadata.authors.first ?? "")
        guard !title.core.isEmpty, !author.isEmpty else { return [] }
        return (byCore[title.core] ?? []).filter { $0.author == author }.map(\.book)
    }

    /// Every book a set of details could be, the surest kind of match alone: the one its
    /// edition names, else all of its title and author, else all that differ by a subtitle.
    func candidates(for metadata: BookMetadata) -> [Book] {
        guard let match = match(for: metadata) else { return [] }
        let fitting: [Book]
        switch match.strength {
        case .audibleID, .isbn: return [match.book]
        case .sure: fitting = sameAuthorAndTitle(as: metadata)
        case .possible:
            let title = TitleMatch.parts(metadata.title), author = KnownNames.authorKey(metadata.authors.first ?? "")
            let close = (byCore[title.core] ?? []) + (title.head.map { byCore[$0] ?? [] } ?? []) + (byHead[title.core] ?? [])
            fitting = close.filter { author.isEmpty || $0.author == author }.map(\.book)
        }
        var seen: Set<Int64> = []
        return fitting.filter { $0.id.map { seen.insert($0).inserted } ?? false }
            .sorted { ($0.dateAdded, $0.id ?? .max) < ($1.dateAdded, $1.id ?? .max) }
    }

    /// As `LibraryService.existingMatches(for:)` describes.
    func match(for metadata: BookMetadata) -> ExistingMatch? {
        let asin = Self.key(metadata.asin)
        if !asin.isEmpty, let match = Self.earliest(byAudibleId[asin] ?? []) {
            return ExistingMatch(book: match, strength: .audibleID)
        }

        // One book only: two books sharing an ISBN are two editions, and no guess is made between them.
        if let isbn = HardcoverMatching.isbn13(metadata.isbn) {
            // An ASIN names one product: a book with another ASIN than the details' is another thing.
            let sameISBN = (byISBN[isbn] ?? []).filter { book in
                asin.isEmpty || Self.key(book.asin).isEmpty || Self.key(book.asin) == asin
            }
            if sameISBN.count == 1, let match = sameISBN.first { return ExistingMatch(book: match, strength: .isbn) }
        }

        let title = TitleMatch.parts(metadata.title)
        guard !title.core.isEmpty else { return nil }
        let author = KnownNames.authorKey(metadata.authors.first ?? "")
        let sameCore = byCore[title.core] ?? []
        if author.isEmpty {
            // No author to compare: the same title is worth asking about, no more.
            return Self.earliest(sameCore.map(\.book)).map { ExistingMatch(book: $0, strength: .possible) }
        }
        if let match = Self.earliest(sameCore.filter { $0.author == author }.map(\.book)) {
            return ExistingMatch(book: match, strength: .sure)
        }
        // The same up to a subtitle: the details' title before its subtitle is the book's
        // whole title, or the book's before its subtitle is the details' whole title.
        let upToSubtitle = (title.head.map { byCore[$0] ?? [] } ?? []) + (byHead[title.core] ?? [])
        return Self.earliest(upToSubtitle.filter { $0.author == author }.map(\.book))
            .map { ExistingMatch(book: $0, strength: .possible) }
    }
}

import Foundation
import GRDB

/// Where the user is with a book. Set by hand; one status covers every form of the book.
public enum ReadStatus: String, Codable, Sendable, CaseIterable {
    case unread
    case inProgress
    case finished
    /// Given up on. Saved as "didNotFinish", which 1.0 cannot read.
    case didNotFinish

    /// How far along a status is: unread 0, begun 1, finished 2. Did not finish is begun.
    /// Where two are equal, the one already held is kept.
    public var rank: Int {
        switch self {
        case .unread: 0
        case .inProgress, .didNotFinish: 1
        case .finished: 2
        }
    }
}

/// A place other than the library's own files where a book can be held.
public enum ExternalKind: String, Codable, Sendable, CaseIterable {
    case audible
    /// Owned as a Kindle book: always an ebook.
    case kindle
    case appleBooks, googlePlay, kobo, nook, libroFm, chirp, everand, spotify
    /// Lending libraries.
    case libby, hoopla, borrowBox, cloudLibrary
    /// Anywhere else: the copy says where in its `placeName`.
    case other

    public var title: String {
        switch self {
        case .audible: "Audible"
        case .kindle: "Kindle"
        case .appleBooks: "Apple Books"
        case .googlePlay: "Google Play Books"
        case .kobo: "Kobo"
        case .nook: "Nook"
        case .libroFm: "Libro.fm"
        case .chirp: "Chirp"
        case .everand: "Everand"
        case .spotify: "Spotify"
        case .libby: "Libby"
        case .hoopla: "Hoopla"
        case .borrowBox: "BorrowBox"
        case .cloudLibrary: "cloudLibrary"
        case .other: "Somewhere else"
        }
    }

    /// True for a place that lends: what is held there is borrowed unless said otherwise.
    public var lends: Bool {
        switch self {
        case .libby, .hoopla, .borrowBox, .cloudLibrary: true
        default: false
        }
    }
}

/// How a book is held in a place that is not the library's own files.
public enum Holding: String, Codable, Sendable, CaseIterable {
    /// Bought: the owner's to keep.
    case purchased
    /// There while a subscription lasts.
    case included
    /// On loan, perhaps until a date.
    case borrowed
    /// On a list there; whether it is owned is not known.
    case saved

    public var title: String {
        switch self {
        case .purchased: "Purchased"
        case .included: "Included"
        case .borrowed: "Borrowed"
        case .saved: "Saved"
        }
    }
}

/// One place a book is held other than as files in the library.
public struct ExternalCopy: Codable, Equatable, Hashable, Sendable {
    public var kind: ExternalKind
    /// What it is there: `.audio` or `.ebook`. Never `.extra`.
    public var form: FileRole
    /// Which store, for a kind that has several: an `AudibleStore` raw value.
    public var store: String?
    /// The item's ID there: an ASIN for Audible.
    public var itemId: String?
    /// The place's name, for a kind of `.other`.
    public var placeName: String?
    /// How it is held; nil when nobody has said, which reads as owned.
    public var holding: Holding?
    /// When it was bought or borrowed, when that is known.
    public var since: Date?
    /// When a loan ends, when that is known.
    public var until: Date?
    /// When the place was last asked, or the owner last said: a loan read a month ago
    /// is a month old.
    public var asOf: Date?

    public init(
        kind: ExternalKind, form: FileRole, store: String? = nil, itemId: String? = nil, placeName: String? = nil,
        holding: Holding? = nil, since: Date? = nil, until: Date? = nil, asOf: Date? = nil
    ) {
        self.kind = kind
        self.form = form
        self.store = store
        self.itemId = itemId
        self.placeName = placeName
        self.holding = holding
        self.since = since
        self.until = until
        self.asOf = asOf
    }

    private enum CodingKeys: String, CodingKey {
        case kind, form, store, itemId, placeName, holding, since, until, asOf
    }

    /// The place and the form must be ones this code knows: a copy that is not is left
    /// for `StoredCopies` to keep unread. The rest is taken when it can be read, and a
    /// value written by a newer version (another way of holding) reads as not said.
    /// Dates are seconds since 1970, whatever the coder around them would have chosen.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(ExternalKind.self, forKey: .kind)
        form = try c.decode(FileRole.self, forKey: .form)
        store = (try? c.decodeIfPresent(String.self, forKey: .store)) ?? nil
        itemId = (try? c.decodeIfPresent(String.self, forKey: .itemId)) ?? nil
        placeName = (try? c.decodeIfPresent(String.self, forKey: .placeName)) ?? nil
        holding = (try? c.decodeIfPresent(Holding.self, forKey: .holding)) ?? nil
        func date(_ key: CodingKeys) -> Date? {
            ((try? c.decodeIfPresent(Double.self, forKey: key)) ?? nil).map(Date.init(timeIntervalSince1970:))
        }
        since = date(.since)
        until = date(.until)
        asOf = date(.asOf)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(form, forKey: .form)
        try c.encodeIfPresent(store, forKey: .store)
        try c.encodeIfPresent(itemId, forKey: .itemId)
        try c.encodeIfPresent(placeName, forKey: .placeName)
        try c.encodeIfPresent(holding, forKey: .holding)
        try c.encodeIfPresent(since?.timeIntervalSince1970, forKey: .since)
        try c.encodeIfPresent(until?.timeIntervalSince1970, forKey: .until)
        try c.encodeIfPresent(asOf?.timeIntervalSince1970, forKey: .asOf)
    }

    /// What the place is called: its own name, or the one the owner gave it.
    public var placeTitle: String {
        kind == .other ? (placeName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? kind.title : kind.title
    }

    /// What makes two copies the same copy: the place and the form. A book has one of each.
    public var identity: String {
        let name = kind == .other ? placeTitle.lowercased() : ""
        return "\(kind.rawValue)/\(name)/\(form.rawValue)"
    }

    /// True for a loan whose end has passed.
    public func hasEnded(by now: Date = Date()) -> Bool {
        holding == .borrowed && until.map { $0 < now } == true
    }

    /// How it is held, in a few words: "Purchased", "Borrowed, 12 days left", "Borrowed,
    /// ended 3 Dec 2026", "Owned" when nobody has said.
    public func status(now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let holding else { return "Owned" }
        guard holding == .borrowed, let until else { return holding.title }
        if until < now {
            let day = until.formatted(.dateTime.day().month(.abbreviated).year())
            return "Borrowed, ended \(day)"
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: until)).day ?? 0
        switch days {
        case ..<1: return "Borrowed, ends today"
        case 1: return "Borrowed, 1 day left"
        default: return "Borrowed, \(days) days left"
        }
    }

    /// The list without repeats: the first of each stays where it is. The same place and
    /// form under another shop's country, or another of the shop's numbers, is another copy.
    static func withoutDuplicates(_ copies: [ExternalCopy]) -> [ExternalCopy] {
        var seen = Set<String>()
        return copies.filter { seen.insert("\($0.identity)/\($0.store ?? "")/\($0.itemId ?? "")").inserted }
    }
}

/// Any JSON value, kept exactly as it was read so that it can be written back: what an
/// entry this version cannot read is kept as, and what a book's values for the owner's
/// own fields are stored as.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Double.self) {
            self = .number(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let value): try c.encode(value)
        case .number(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .array(let value): try c.encode(value)
        case .object(let value): try c.encode(value)
        }
    }
}

/// A book's external copies as they are stored: one list, of which this code reads the
/// copies it knows. An entry it cannot read (a kind added by a newer version, say) is
/// kept exactly as it was and written back after the others, so that an older version
/// changing a book never loses what a newer one recorded.
struct StoredCopies: Codable, Equatable, Sendable {
    /// The copies this code can read, without repeats.
    var known: [ExternalCopy] = []
    /// Everything else that was in the list, untouched.
    var unread: [JSONValue] = []

    init() {}

    private enum Entry: Decodable {
        case known(ExternalCopy)
        case unread(JSONValue)

        init(from decoder: Decoder) throws {
            if let copy = try? ExternalCopy(from: decoder), copy.form != .extra {
                self = .known(copy)
            } else {
                self = .unread(try JSONValue(from: decoder))
            }
        }
    }

    init(from decoder: Decoder) throws {
        var list = try decoder.unkeyedContainer()
        var known: [ExternalCopy] = []
        while !list.isAtEnd {
            switch try list.decode(Entry.self) {
            case .known(let copy): known.append(copy)
            case .unread(let value): unread.append(value)
            }
        }
        self.known = ExternalCopy.withoutDuplicates(known)
    }

    func encode(to encoder: Encoder) throws {
        var list = encoder.unkeyedContainer()
        for copy in known { try list.encode(copy) }
        for value in unread { try list.encode(value) }
    }
}

/// One catalogued book: a single entry for every form of it (audio, ebook, extras).
/// Columns mirror `BookMetadata` plus library bookkeeping.
public struct Book: Codable, Equatable, Identifiable, Sendable,
    FetchableRecord, MutablePersistableRecord
{
    public static let databaseTableName = "book"

    public var id: Int64?

    public var title: String
    public var subtitle: String?
    public var authors: [String]
    public var narrators: [String]
    public var series: String?
    public var seriesNumber: String?
    /// The book's genres in order, the main one first. No genre is there twice.
    public var genres: [String]
    /// The genre wording the book had from its source (a file's tag, or a lookup), unchanged.
    public var genreSource: String?
    /// The genre tag as the book's files last had it: what was read from them when they
    /// were brought in, and after that what was last written into them. Nil when they
    /// had none. It says, without opening a file, whether the files hold the book's genres.
    public var genreTag: String? = nil
    public var year: Int?
    public var publisher: String?
    public var summary: String?
    public var language: String?
    public var isbn: String?
    public var asin: String?
    public var durationSeconds: Double?
    public var pageCount: Int?
    /// The words in the book's ebook, counted from its text. Nil while it has not been
    /// counted; 0 when it was tried and could not be.
    public var wordCount: Int? = nil

    public var tags: [String]
    /// 0 (unrated) to 5.
    public var rating: Int
    /// Folder relative to the library root; nil while the book is not filed.
    public var folderPath: String?
    public var needsAttention: Bool
    /// Kept out of every list, count and search until the owner asks to see hidden books.
    public var isHidden = false
    public var dateAdded: Date
    /// Change with `setReadStatus(_:on:)` so the dates stay consistent.
    public var readStatus: ReadStatus {
        didSet { (storedStatus, gaveUp) = Self.stored(readStatus) }
    }
    /// The status as the catalogue keeps it, in the three words 1.0 knows: a book given
    /// up on is kept as in progress, with `gaveUp` beside it. 1.0 reads it as begun and
    /// cannot be stopped from opening the library by it; 1.1 reads it as given up on
    /// while the two still agree.
    private var storedStatus: ReadStatus = .unread
    private var gaveUp = false

    private static func stored(_ status: ReadStatus) -> (ReadStatus, Bool) {
        status == .didNotFinish ? (.inProgress, true) : (status, false)
    }
    public var dateStarted: Date?
    public var dateFinished: Date?
    /// Fields that no file of this book holds; they live in the database only.
    public var appOnlyFields: [MetadataField] = []
    /// Where the book is owned other than as files in the library. Never holds the same
    /// copy twice (same kind, form, store and item ID); order is kept. A book with no
    /// files is valid only while this is not empty.
    ///
    /// Copies recorded by a newer version, which this one cannot read, are not listed
    /// here, and are kept with the book whatever is done to this list.
    public var externalCopies: [ExternalCopy] {
        get { storedCopies.known }
        set { storedCopies.known = ExternalCopy.withoutDuplicates(newValue) }
    }

    /// The copies as stored, with those this code cannot read.
    var storedCopies = StoredCopies()

    /// Whether the audiobook is unabridged, abridged or a dramatisation, with how that
    /// is known; nil when it is not known. Kept in the catalogue only: never written
    /// into a file's tags.
    public var editionKind: EditionKindNote? = nil
    /// True when the audio files the book was imported from were numbered with gaps
    /// (1, 2, 4): it may be incomplete, and its length is no sign of an abridgement.
    /// Recorded at import, because filing gives the parts new names.
    public var partsAppearMissing = false
    /// What ties this entry to the other editions of the same book that the library
    /// has (another language, another narrator, a dramatisation): entries with the
    /// same key are editions of one work. Nil for a book that stands alone. Kept in
    /// the catalogue and in the details file beside the book, never in a file's tags.
    public var workKey: String? = nil
    /// For an edition that shares its title with another edition of the same work:
    /// what its folder's name says after the title, in brackets, to tell the two
    /// apart ("German", "read by Scott Brick"). Nil for any other book. Worked out
    /// when editions are linked; never written into a file's tags.
    public var editionSuffix: String? = nil
    /// True for a book that was added where its files are and is kept there: its
    /// files are outside the library folder and are never moved or written to. Its
    /// details live in the catalogue alone until it is brought into the library.
    public var keptOutside = false
    /// The book's values for the fields the owner has defined, each under its field's
    /// number as text. In the catalogue only: no file holds them. A value this version
    /// makes nothing of is kept as it is.
    public var customValues: [String: JSONValue] = [:]

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, authors, narrators, series, seriesNumber, genres, genreSource, genreTag
        case year, publisher, summary
        case language, isbn, asin, durationSeconds, pageCount, wordCount, tags, rating, folderPath, needsAttention, isHidden
        case dateAdded, dateStarted, dateFinished, appOnlyFields
        case storedStatus = "readStatus", gaveUp
        case storedCopies = "externalCopies"
        case editionKind, partsAppearMissing, workKey, editionSuffix, keptOutside, customValues
    }

    /// True when the book is owned somewhere other than as files in the library.
    public var isOwnedElsewhere: Bool { !externalCopies.isEmpty }

    public func isOwned(on kind: ExternalKind) -> Bool {
        externalCopies.contains { $0.kind == kind }
    }

    public init(
        metadata: BookMetadata, folderPath: String? = nil,
        needsAttention: Bool = false, dateAdded: Date = Date()
    ) {
        self.id = nil
        self.title = metadata.title
        self.subtitle = metadata.subtitle
        self.authors = metadata.authors
        self.narrators = metadata.narrators
        self.series = metadata.series
        self.seriesNumber = metadata.seriesNumber
        self.genres = GenreName.distinct(metadata.genres)
        self.genreSource = metadata.genreSource
        self.year = metadata.year
        self.publisher = metadata.publisher
        self.summary = metadata.summary
        self.language = metadata.language
        self.isbn = metadata.isbn
        self.asin = metadata.asin
        self.durationSeconds = metadata.durationSeconds
        self.pageCount = metadata.pageCount
        self.tags = []
        self.rating = 0
        self.folderPath = folderPath
        self.needsAttention = needsAttention
        self.dateAdded = dateAdded
        self.readStatus = .unread
        self.dateStarted = nil
        self.dateFinished = nil
    }

    func hasSameReading(as other: Book) -> Bool {
        readStatus == other.readStatus && dateStarted == other.dateStarted && dateFinished == other.dateFinished
    }

    mutating func takeReading(of other: Book) {
        (readStatus, dateStarted, dateFinished) = (other.readStatus, other.dateStarted, other.dateFinished)
    }

    /// Sets the read status and keeps the dates consistent with it:
    /// unread clears both; in progress records when it started and clears the
    /// finish date; finished records the finish date (and a start date if none); did not
    /// finish changes neither date.
    public mutating func setReadStatus(_ status: ReadStatus, on date: Date = Date()) {
        readStatus = status
        switch status {
        case .unread:
            dateStarted = nil
            dateFinished = nil
        case .inProgress:
            dateStarted = dateStarted ?? date
            dateFinished = nil
        case .finished:
            dateStarted = dateStarted ?? date
            dateFinished = date
        case .didNotFinish:
            // Both dates stay: when it was begun, and any earlier finish.
            break
        }
    }

    /// Tolerant of fields that are absent: a row or a saved snapshot written before a
    /// field existed still decodes, the missing field taking its default. Add every new
    /// field here with `decodeIfPresent`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        authors = try c.decodeIfPresent([String].self, forKey: .authors) ?? []
        narrators = try c.decodeIfPresent([String].self, forKey: .narrators) ?? []
        series = try c.decodeIfPresent(String.self, forKey: .series)
        seriesNumber = try c.decodeIfPresent(String.self, forKey: .seriesNumber)
        if let list = try c.decodeIfPresent([String].self, forKey: .genres) {
            genres = GenreName.distinct(list)
            genreSource = try c.decodeIfPresent(String.self, forKey: .genreSource)
            genreTag = try c.decodeIfPresent(String.self, forKey: .genreTag)
        } else {
            // A snapshot saved before a book had several genres holds one text: it is
            // the source wording and gives the genres, and it is what the files held.
            let old = try decoder.container(keyedBy: BookMetadata.EarlierKeys.self)
            let text = try old.decodeIfPresent(String.self, forKey: .genre)
            (genres, genreSource) = BookMetadata.genres(fromEarlier: text)
            genreTag = text
        }
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        publisher = try c.decodeIfPresent(String.self, forKey: .publisher)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        isbn = try c.decodeIfPresent(String.self, forKey: .isbn)
        asin = try c.decodeIfPresent(String.self, forKey: .asin)
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        pageCount = try c.decodeIfPresent(Int.self, forKey: .pageCount)
        wordCount = try c.decodeIfPresent(Int.self, forKey: .wordCount)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        rating = try c.decodeIfPresent(Int.self, forKey: .rating) ?? 0
        folderPath = try c.decodeIfPresent(String.self, forKey: .folderPath)
        needsAttention = try c.decodeIfPresent(Bool.self, forKey: .needsAttention) ?? false
        isHidden = try c.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        dateAdded = try c.decodeIfPresent(Date.self, forKey: .dateAdded) ?? Date(timeIntervalSinceReferenceDate: 0)
        // "didNotFinish" as itself was written by 1.1 test builds; it is read still.
        let stored = try c.decodeIfPresent(ReadStatus.self, forKey: .storedStatus) ?? .unread
        let gaveUp = (try? c.decodeIfPresent(Bool.self, forKey: .gaveUp)) ?? false
        readStatus = stored == .inProgress && gaveUp ? .didNotFinish : stored
        (storedStatus, self.gaveUp) = Self.stored(readStatus)
        dateStarted = try c.decodeIfPresent(Date.self, forKey: .dateStarted)
        dateFinished = try c.decodeIfPresent(Date.self, forKey: .dateFinished)
        appOnlyFields = try c.decodeIfPresent([MetadataField].self, forKey: .appOnlyFields) ?? []
        // Text that is no such list counts as no values: what the owner's fields hold must
        // never make the book itself unreadable.
        customValues = (try? c.decodeIfPresent([String: JSONValue].self, forKey: .customValues)) ?? [:]
        // A copy this code cannot read (a kind added by a newer version, say) is not
        // listed, and is kept to be written back. Text that is not a list of anything
        // counts as no copies: what a book is owned on must never make the book itself
        // unreadable.
        storedCopies = (try? c.decodeIfPresent(StoredCopies.self, forKey: .storedCopies)) ?? StoredCopies()
        // A value this code cannot read (a kind or a basis added by a newer version)
        // counts as not known: it must never make the book, or an undo snapshot holding
        // it, unreadable.
        editionKind = (try? c.decodeIfPresent(EditionKindNote.self, forKey: .editionKind)) ?? nil
        partsAppearMissing = (try? c.decodeIfPresent(Bool.self, forKey: .partsAppearMissing)) ?? false
        workKey = (try? c.decodeIfPresent(String.self, forKey: .workKey)) ?? nil
        editionSuffix = (try? c.decodeIfPresent(String.self, forKey: .editionSuffix)) ?? nil
        keptOutside = (try? c.decodeIfPresent(Bool.self, forKey: .keptOutside)) ?? false
    }

    /// The descriptive fields as one value.
    public var metadata: BookMetadata {
        get {
            var m = BookMetadata(title: title, authors: authors)
            m.subtitle = subtitle
            m.narrators = narrators
            m.series = series
            m.seriesNumber = seriesNumber
            m.genres = genres
            m.genreSource = genreSource
            m.year = year
            m.publisher = publisher
            m.summary = summary
            m.language = language
            m.isbn = isbn
            m.asin = asin
            m.durationSeconds = durationSeconds
            m.pageCount = pageCount
            return m
        }
        set {
            title = newValue.title
            subtitle = newValue.subtitle
            authors = newValue.authors
            narrators = newValue.narrators
            series = newValue.series
            seriesNumber = newValue.seriesNumber
            genres = GenreName.distinct(newValue.genres)
            genreSource = newValue.genreSource
            year = newValue.year
            publisher = newValue.publisher
            summary = newValue.summary
            language = newValue.language
            isbn = newValue.isbn
            asin = newValue.asin
            durationSeconds = newValue.durationSeconds
            pageCount = newValue.pageCount
        }
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// Every genre a book is stored with is in the library's list: a name the list does
    /// not have yet joins it as one of the owner's own, in Other. Called by the database
    /// whenever a book is inserted or updated.
    public func willSave(_ db: Database) throws {
        try LibraryStore.addOwnGenres(db, named: genres)
    }
}

/// One genre of a library's list, with the number of books that have it.
public struct GenreEntry: Equatable, Sendable, Identifiable {
    public var name: String
    public var group: GenreGroup
    /// The name the app ships this genre under; nil for one of the owner's own.
    public var builtInName: String?
    /// True for a built-in genre that has been merged away: it is kept, out of sight.
    public var isHidden: Bool
    public var bookCount: Int
    /// For a built-in genre merged away: the name of the genre it was merged into.
    public var mergedInto: String?

    public var id: String { name }

    public init(
        name: String, group: GenreGroup, builtInName: String? = nil, isHidden: Bool = false, bookCount: Int = 0,
        mergedInto: String? = nil
    ) {
        self.name = name
        self.group = group
        self.builtInName = builtInName
        self.isHidden = isHidden
        self.bookCount = bookCount
        self.mergedInto = mergedInto
    }
}

/// One file belonging to a book.
public struct BookFile: Codable, Equatable, Identifiable, Sendable,
    FetchableRecord, MutablePersistableRecord
{
    public static let databaseTableName = "bookFile"

    public var id: Int64?
    public var bookId: Int64?
    /// Relative to the library root, or absolute (leading "/") for files left in place.
    public var path: String
    public var format: FileFormat
    public var role: FileRole
    /// Order within the book, starting at 0: audio parts first, then ebooks, then extras.
    public var position: Int
    /// Why the last attempt to write this file's tags failed, or nil.
    public var writeProblem: String? = nil
    /// The file's own name (with extension) when it was first filed as an extra. Kept
    /// through role changes, so a file that becomes an extra again gets its name back.
    /// Nil for a file that has never been an extra.
    public var originalName: String? = nil
    /// Set for an MP3 whose length header states a length the audio does not have, as
    /// found when the file was last read. Nil for a file with nothing wrong, and for one
    /// that has not been measured.
    public var lengthProblem: LengthProblem? = nil
    /// Set for an MP3 whose length had to be measured and could not be, as found when the
    /// file was last read: the length counted for it is the one it states. It holds for
    /// the file as it was then (`UnmeasuredLength.describes`).
    public var lengthUnmeasured: UnmeasuredLength? = nil
    /// Set when the file was read through and found to state its length rightly, so
    /// that it need not be read through again while it stays as it is.
    public var lengthMeasured: MeasuredLength? = nil
    /// What told this file from every other when it came into the library, before
    /// anything was written into it (`BookScanner.fingerprint`): so that the same file
    /// met again is known. Nil for a file that came in before this was kept.
    public var arrivedPrint: String? = nil
    /// What tells this file by what it holds, its tags aside (`ContentPrint`): it
    /// stays the same whatever the app writes into the file. Nil until it has been
    /// worked out; empty for a file it cannot be worked out for.
    public var contentPrint: String? = nil
    /// The content prints this file had before, newest first, kept when the file's own
    /// sound or text changed (a mend): so that the file it was made from, met again, is
    /// still known, and what was kept against the old print can follow the new one. At
    /// most `mostEarlierPrints`. Empty for a file that has never changed.
    public var earlierPrints: [String] = []
    /// What reading the file through last found wrong with it, with the size and date
    /// it had then (`FileChecked`). Nil for a file that has not been read through.
    public var checked: FileChecked? = nil

    public init(path: String, format: FileFormat, role: FileRole, position: Int) {
        self.id = nil
        self.bookId = nil
        self.path = path
        self.format = format
        self.role = role
        self.position = position
    }

    /// How many earlier prints a file keeps: more than a file is ever mended, and a row
    /// that cannot grow without end.
    public static let mostEarlierPrints = 20

    /// Every print the file is known by: its own (when it has one), then the earlier
    /// ones, none twice.
    public var allPrints: [String] {
        Self.joinedPrints((contentPrint ?? "").isEmpty ? [] : [contentPrint ?? ""], earlierPrints)
    }

    /// The rule for a file whose sound or text has changed: the print it has now goes to
    /// the front of the earlier ones (once), and the new print is its own. A file with
    /// no print of its own has none to keep. It is a rule of the row, so that the store
    /// and an operation that writes the rows afresh (`LibraryService.commit` deletes a
    /// book's rows and inserts them again) change a print the same way.
    public mutating func replacePrint(with print: String) {
        if let old = contentPrint, !old.isEmpty {
            // The oldest is the file's own, before the print it has now is put first.
            let oldest = earlierPrints.last ?? old
            earlierPrints.removeAll { $0 == old }
            earlierPrints.insert(old, at: 0)
            earlierPrints = Self.capped(earlierPrints, keeping: oldest)
        }
        contentPrint = print
    }

    /// The rule for undoing a change of sound or text: the file has the print it had
    /// then, and the earlier prints stay as they are. They are never taken out by an
    /// undo, since a file once had them and may be met again by any one of them.
    public mutating func restorePrint(to print: String?) {
        contentPrint = print
    }

    /// A list of prints, newest first, brought down to `mostEarlierPrints`. `oldest` is
    /// the row's own oldest print, the one the file came into the library with: it stays
    /// (at the end), and what is dropped is the oldest of the rest. Named by the caller,
    /// since the last of a list that was joined from two is not necessarily it. With none
    /// named, the oldest entries go.
    static func capped(_ prints: [String], keeping oldest: String?) -> [String] {
        guard prints.count > mostEarlierPrints else { return prints }
        guard let oldest else { return Array(prints.prefix(mostEarlierPrints)) }
        return Array(prints.filter { $0 != oldest }.prefix(mostEarlierPrints - 1)) + [oldest]
    }

    /// Two lists of prints as one: the first's entries, then those of the second it
    /// lacks, none twice.
    static func joinedPrints(_ first: [String], _ second: [String]) -> [String] {
        var seen = Set<String>()
        return (first + second).filter { seen.insert($0).inserted }
    }

    /// Tolerant of optional fields that are absent, as `Book` is; what says which file
    /// this is and what it is (path, format, role) must be there.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int64.self, forKey: .id)
        bookId = try c.decodeIfPresent(Int64.self, forKey: .bookId)
        path = try c.decode(String.self, forKey: .path)
        format = try c.decode(FileFormat.self, forKey: .format)
        role = try c.decode(FileRole.self, forKey: .role)
        position = try c.decodeIfPresent(Int.self, forKey: .position) ?? 0
        writeProblem = try c.decodeIfPresent(String.self, forKey: .writeProblem)
        originalName = try c.decodeIfPresent(String.self, forKey: .originalName)
        // A value this code cannot read counts as none: it must never make the file's
        // row, or an undo snapshot holding it, unreadable.
        lengthProblem = (try? c.decodeIfPresent(LengthProblem.self, forKey: .lengthProblem)) ?? nil
        lengthUnmeasured = (try? c.decodeIfPresent(UnmeasuredLength.self, forKey: .lengthUnmeasured)) ?? nil
        lengthMeasured = (try? c.decodeIfPresent(MeasuredLength.self, forKey: .lengthMeasured)) ?? nil
        arrivedPrint = (try? c.decodeIfPresent(String.self, forKey: .arrivedPrint)) ?? nil
        contentPrint = (try? c.decodeIfPresent(String.self, forKey: .contentPrint)) ?? nil
        checked = (try? c.decodeIfPresent(FileChecked.self, forKey: .checked)) ?? nil
        earlierPrints = (try? c.decodeIfPresent([String].self, forKey: .earlierPrints)) ?? []
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// A user-made list of books.
public struct BookCollection: Codable, Equatable, Identifiable, Sendable,
    FetchableRecord, MutablePersistableRecord
{
    public static let databaseTableName = "collection"

    public var id: Int64?
    public var name: String

    public init(name: String) {
        self.id = nil
        self.name = name
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// Fields the sidebar can browse by.
public enum BrowseField: String, Sendable, CaseIterable {
    case authors, narrators, series, genre

    /// The column of the book table the field is kept in.
    var column: String {
        self == .genre ? "genres" : rawValue
    }

    /// True for columns holding a JSON array of strings.
    var isList: Bool {
        self == .authors || self == .narrators || self == .genre
    }
}

/// A watch folder as it is stored. Dates in this table and in the ledger are kept as
/// numbers, so that they come back exactly as they went in.
struct WatchFolderRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "watchFolder"
    static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .timeIntervalSinceReferenceDate
    }
    static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSinceReferenceDate
    }

    var id: Int64?
    var path: String
    var mode: WatchFolderMode
    var isEnabled: Bool
    var includesPDFs: Bool
    var addedAt: Date

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// The folder this row describes; nil for a row not yet stored.
    var folder: WatchFolder? {
        guard let id else { return nil }
        return WatchFolder(
            id: id, path: path, mode: mode, isEnabled: isEnabled, includesPDFs: includesPDFs, addedAt: addedAt)
    }
}

/// Why a file under a watch folder is not offered in the inbox.
enum InboxEntryState: String, Codable, Sendable {
    /// It was there when the folder was added.
    case baseline
    /// The owner dismissed it.
    case dismissed
    /// It was imported and left where it was.
    case imported
}

/// One line of the inbox ledger: a file not to offer, as it was when that was decided.
/// A file whose size or modification date has changed since is a different file.
struct InboxEntryRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "inboxEntry"
    static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .timeIntervalSinceReferenceDate
    }
    static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSinceReferenceDate
    }

    var id: Int64?
    var folderId: Int64
    /// Absolute, as the folder's listing spelled it.
    var path: String
    var size: Int64
    var modifiedAt: Date
    var state: InboxEntryState

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// A library series tied to an Audible series, as it is stored. The date is kept as a
/// number, so that it comes back exactly as it went in.
struct SeriesLinkRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "seriesLink"
    static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .timeIntervalSinceReferenceDate
    }
    static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSinceReferenceDate
    }

    var id: Int64?
    /// What says which series this is: the value of the books' `series` column.
    var seriesKey: String
    var seriesName: String
    var audibleSeriesId: String
    var audibleSeriesTitle: String
    /// An `AudibleStore` raw value.
    var store: String
    var checkedAt: Date
    /// A `SeriesSource` raw value: whose list this is. For one that is not Audible's,
    /// `audibleSeriesId` and `audibleSeriesTitle` hold that source's id and title for
    /// the series, and `store` says nothing.
    var source: String = SeriesSource.audible.rawValue
    /// A `SeriesLinkOrigin` raw value: how the list came to be the series' list.
    var origin: String = SeriesLinkOrigin.first.rawValue
    /// For a list kept because an earlier source was passed over: that source and why,
    /// as `SeriesPass.stored` writes it. Nil otherwise.
    var fellFrom: String?

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// One book of a series as Audible lists it, as it is stored: a `SeriesEntry` with what
/// is known of its preferred edition.
struct SeriesEntryRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "seriesEntry"
    static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .timeIntervalSinceReferenceDate
    }
    static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSinceReferenceDate
    }

    var id: Int64?
    var linkId: Int64
    /// Its place in the series, from 0.
    var position: Int
    var number: String?
    var sort: Double
    /// The preferred edition's title.
    var title: String
    /// Every edition's ASIN, the preferred first.
    var asins: [String]
    /// Every title its editions go by, the preferred's first.
    var titles: [String]
    var authors: [String]
    var narrators: [String]
    var minutes: Int?
    var isAbridged: Bool?
    var releaseDate: Date?
    var isHidden: Bool
    /// The ISBNs its editions give, the preferred's first.
    var isbns: [String] = []

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// The row for an entry, not yet stored and not hidden.
    init(_ entry: SeriesEntry) {
        id = nil
        linkId = 0
        position = 0
        number = entry.number
        sort = entry.sort.isFinite ? entry.sort : .greatestFiniteMagnitude
        title = entry.preferred.title
        asins = entry.ids
        titles = entry.titles
        isbns = entry.isbns
        authors = entry.preferred.authors
        narrators = entry.preferred.narrators
        minutes = entry.preferred.minutes
        isAbridged = entry.preferred.isAbridged
        releaseDate = entry.preferred.releaseDate
        isHidden = false
    }

    /// The entry this row holds. Its preferred edition carries the entry's own number
    /// and ordering value.
    var entry: SeriesEntry {
        SeriesEntry(
            number: number, sort: sort,
            preferred: SeriesEdition(
                id: asins.first ?? "", title: title, number: number, sort: sort, authors: authors,
                narrators: narrators, minutes: minutes, isAbridged: isAbridged, releaseDate: releaseDate,
                isbn: isbns.first),
            ids: asins, titles: titles.isEmpty ? [title] : titles, isbns: isbns)
    }
}

/// One sending of a book to the phone, as it is stored. The date is kept as a number, so
/// that it comes back exactly as it went in.
struct SentRecordRow: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "sentRecord"
    static func databaseDateEncodingStrategy(for column: String) -> DatabaseDateEncodingStrategy {
        .timeIntervalSinceReferenceDate
    }
    static func databaseDateDecodingStrategy(for column: String) -> DatabaseDateDecodingStrategy {
        .timeIntervalSinceReferenceDate
    }

    var id: Int64?
    var bookId: Int64
    var sentAt: Date
    /// A `SendMethod` raw value.
    var method: String
    /// A `SendFingerprint` as JSON.
    var fingerprint: String

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// The send this row holds; nil when it cannot be read.
    var record: SentRecord? {
        guard let method = SendMethod(rawValue: method),
              let fingerprint = try? JSONDecoder().decode(SendFingerprint.self, from: Data(fingerprint.utf8))
        else { return nil }
        return SentRecord(bookId: bookId, sentAt: sentAt, method: method, fingerprint: fingerprint)
    }
}

public extension BookKind {
    /// The kind of a book in the library, by its files.
    init(of files: [BookFile]) {
        self.init(files: files.map { ($0.role, $0.format) })
    }
}

import Foundation

/// What a file is to its book.
public enum FileRole: String, Codable, Sendable, CaseIterable {
    /// The audiobook: one file, or one of its ordered parts.
    case audio
    /// The readable text of the book.
    case ebook
    /// Accompanying material (companion PDF, map, appendix). Never modified.
    case extra
}

/// The format of a book's file. What the catalogue holds is its name, in small letters.
///
/// A name this version does not know is kept as it is (`other`): a later version put
/// it there, for a kind of file this one cannot open. Such a file is listed, is never
/// opened or changed, and its row is written back with the name it came with. No file
/// is given such a format by this version: `init?(url:)` knows only the formats named here.
public enum FileFormat: Hashable, Sendable {
    case m4b, m4a, mp3, epub, pdf, mobi, azw3
    /// Ebooks that are filed and listed but never opened or changed, like MOBI and
    /// AZW3: their details come from their names and from lookups.
    case djvu, prc, azw, fb2, lit, chm
    /// Comics: an archive of pages, filed and listed, never changed inside. Its first
    /// page is its cover, and what it says of itself is in a `ComicInfo.xml` within.
    case cbz, cbr, cb7
    /// A format a later version knows and this one does not, by the name the catalogue has for it.
    case other(String)

    /// True for a format the app files without reading or writing what is inside.
    public var isKeptAsItIs: Bool {
        switch self {
        case .mobi, .azw3, .djvu, .prc, .azw, .fb2, .lit, .chm, .cbz, .cbr, .cb7, .other: true
        case .m4b, .m4a, .mp3, .epub, .pdf: false
        }
    }

    /// True for a comic's archive.
    public var isComic: Bool {
        switch self {
        case .cbz, .cbr, .cb7: true
        case .m4b, .m4a, .mp3, .epub, .pdf, .mobi, .azw3, .djvu, .prc, .azw, .fb2, .lit, .chm, .other: false
        }
    }

    /// True for a format this version knows.
    public var isKnown: Bool {
        if case .other = self { return false }
        return true
    }

    /// Nil when the extension is not a supported book format.
    public init?(url: URL) {
        let named = FileFormat(rawValue: url.pathExtension.lowercased())
        guard let named, named.isKnown else { return nil }
        self = named
    }

    /// The role a file of this format has unless something says otherwise.
    public var defaultRole: FileRole {
        switch self {
        case .m4b, .m4a, .mp3: .audio
        case .epub, .pdf, .mobi, .azw3, .djvu, .prc, .azw, .fb2, .lit, .chm, .cbz, .cbr, .cb7, .other: .ebook
        }
    }
}

extension FileFormat: RawRepresentable, Codable, CaseIterable {
    /// The formats this version knows, in the order they were added.
    public static let allCases: [FileFormat] = [
        .m4b, .m4a, .mp3, .epub, .pdf, .mobi, .azw3, .djvu, .prc, .azw, .fb2, .lit, .chm, .cbz, .cbr, .cb7,
    ]

    /// Never nil: a name this version does not know is `other`, and keeps its name.
    public init?(rawValue: String) {
        self = Self.allCases.first { $0.rawValue == rawValue } ?? .other(rawValue)
    }

    /// Spelled out case by case: comparing two formats goes by their names, so the name
    /// cannot be found by comparing.
    public var rawValue: String {
        switch self {
        case .m4b: "m4b"
        case .m4a: "m4a"
        case .mp3: "mp3"
        case .epub: "epub"
        case .pdf: "pdf"
        case .mobi: "mobi"
        case .azw3: "azw3"
        case .djvu: "djvu"
        case .prc: "prc"
        case .azw: "azw"
        case .fb2: "fb2"
        case .lit: "lit"
        case .chm: "chm"
        case .cbz: "cbz"
        case .cbr: "cbr"
        case .cb7: "cb7"
        case .other(let name): name
        }
    }

    public static func == (a: FileFormat, b: FileFormat) -> Bool { a.rawValue == b.rawValue }

    public func hash(into hasher: inout Hasher) { hasher.combine(rawValue) }
}

/// What kind of book a book is, by the files it has: what decides where it is filed
/// and which list it is counted in.
public enum BookKind: String, Codable, Sendable, CaseIterable {
    /// It has audio, whatever else it has.
    case audiobook
    /// It has no audio, and something to read that is not a comic.
    case ebook
    /// It has no audio, and every file of it that is read is a comic's archive.
    case comic
    /// It has a file of a format this version does not know: a later version's kind of
    /// book, perhaps. It is listed, and left where it is: this version does not file it.
    case notKnown

    /// The kind of a book with these files, each given as its role and its format (nil
    /// for a file of no known format). Extras do not count. A book with no files, or
    /// with extras alone, is an ebook.
    public init(files: [(role: FileRole, format: FileFormat?)]) {
        // A file to listen to or read whose format cannot be told from its name is one
        // this version does not know either.
        if files.contains(where: { $0.format?.isKnown == false || ($0.format == nil && $0.role != .extra) }) {
            self = .notKnown
            return
        }
        if files.contains(where: { $0.role == .audio }) {
            self = .audiobook
            return
        }
        let read = files.filter { $0.role == .ebook }
        self = !read.isEmpty && read.allSatisfy { $0.format?.isComic == true } ? .comic : .ebook
    }

    public var hasAudio: Bool { self == .audiobook }
}

/// Descriptive fields of a book. The cover image is handled separately.
public struct BookMetadata: Codable, Equatable, Sendable {
    public var title: String = ""
    public var subtitle: String?
    public var authors: [String] = []
    public var narrators: [String] = []
    public var series: String?
    /// Free text so "2.5" and "1-3" are possible.
    public var seriesNumber: String?
    /// The book's genres in order, the main one first. No genre is there twice.
    public var genres: [String] = []
    /// The genre wording the book had from its source (a file's tag, or a lookup),
    /// unchanged. For details read from a file it is the file's genre tag as it stands.
    public var genreSource: String?
    public var year: Int?
    public var publisher: String?
    /// The book's description / blurb.
    public var summary: String?
    public var language: String?
    public var isbn: String?
    public var asin: String?
    public var durationSeconds: Double?
    public var pageCount: Int?

    public init() {}

    public init(title: String, authors: [String] = []) {
        self.title = title
        self.authors = authors
    }

    /// Tolerant of fields that are absent, so saved data written before a field existed
    /// still decodes. Add every new field here with `decodeIfPresent`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        authors = try c.decodeIfPresent([String].self, forKey: .authors) ?? []
        narrators = try c.decodeIfPresent([String].self, forKey: .narrators) ?? []
        series = try c.decodeIfPresent(String.self, forKey: .series)
        seriesNumber = try c.decodeIfPresent(String.self, forKey: .seriesNumber)
        if let list = try c.decodeIfPresent([String].self, forKey: .genres) {
            genres = list
            genreSource = try c.decodeIfPresent(String.self, forKey: .genreSource)
        } else {
            // Written before a book had several genres: one text, which is the wording
            // and gives the genres.
            let old = try decoder.container(keyedBy: EarlierKeys.self)
            (genres, genreSource) = Self.genres(fromEarlier: try old.decodeIfPresent(String.self, forKey: .genre))
        }
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        publisher = try c.decodeIfPresent(String.self, forKey: .publisher)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        isbn = try c.decodeIfPresent(String.self, forKey: .isbn)
        asin = try c.decodeIfPresent(String.self, forKey: .asin)
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        pageCount = try c.decodeIfPresent(Int.self, forKey: .pageCount)
    }

    /// The key the one genre text was saved under before a book had several genres.
    enum EarlierKeys: String, CodingKey {
        case genre
    }

    /// What one genre text saved by an earlier version comes to: the text is the source
    /// wording, and the mapping gives the genres.
    static func genres(fromEarlier text: String?) -> (genres: [String], source: String?) {
        guard let text else { return ([], nil) }
        return (GenreMapping.map(.text(text)).names, text)
    }

    /// These details as they go back into the file they were read from: the genre tag
    /// exactly as the file had it, whatever genres it was read as.
    var asReadFromFile: BookMetadata {
        var details = self
        details.genres = genreSource.map { [$0] } ?? []
        return details
    }
}

/// A file on disk together with its role in a book that is not yet in the library.
public struct CandidateFile: Equatable, Sendable {
    public var url: URL
    public var role: FileRole

    public init(url: URL, role: FileRole) {
        self.url = url
        self.role = role
    }
}

/// One completed file transfer, with absolute paths, kept so it can be undone.
public struct MoveRecord: Codable, Equatable, Sendable {
    public var from: String
    public var to: String
    public var wasCopy: Bool

    public init(from: String, to: String, wasCopy: Bool) {
        self.from = from
        self.to = to
        self.wasCopy = wasCopy
    }
}

public extension BookKind {
    /// The kind of a book that is not yet in the library, by its files as they are named.
    init(of files: [CandidateFile]) {
        self.init(files: files.map { ($0.role, FileFormat(url: $0.url)) })
    }
}

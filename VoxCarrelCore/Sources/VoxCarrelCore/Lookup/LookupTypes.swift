import Foundation

/// A place book details can be looked up.
public enum LookupSource: String, Codable, Sendable, CaseIterable {
    case openLibrary, audible, libraryOfCongress
    /// The Metron comic database: asked about comics alone, with the owner's own token.
    case metron
    /// The Grand Comics Database: asked about comics alone. It needs no account for now.
    case gcd

    public var title: String {
        switch self {
        case .openLibrary: "Open Library"
        case .audible: "Audible"
        case .libraryOfCongress: "Library of Congress"
        case .metron: "Metron"
        case .gcd: "Grand Comics Database"
        }
    }

    /// True for a source that knows comics, and is asked about nothing else.
    public var isForComics: Bool { self == .metron || self == .gcd }

    /// True for a source that is asked only with a token of the owner's own, and so is
    /// on while one is saved and has no switch.
    public var needsToken: Bool { self == .metron }
}

/// What a comic is searched for by: the series it is an issue of, its number, and what
/// tells one run of the series from another. Sent only to a source that knows comics.
public struct ComicQuery: Equatable, Sendable {
    /// The series' name, without the run the library adds to it ("Saga", not "Saga (2012)").
    public var series: String
    /// The issue's number, or a collected volume's, as the source writes one: "3".
    public var number: String?
    /// The year the run began, where the library's name for the series says it.
    public var yearBegan: Int?
    /// The number of the run, where the name says that instead.
    public var volume: Int?
    /// True when `number` is a collected volume's, not an issue's: what a source that
    /// does not say which it is gives back is then kept as a volume.
    public var isCollected = false

    public init(series: String, number: String? = nil, yearBegan: Int? = nil, volume: Int? = nil, isCollected: Bool = false) {
        self.isCollected = isCollected
        self.series = series
        self.number = number
        self.yearBegan = yearBegan
        self.volume = volume
    }

    /// What to search for, from a comic's details as the library keeps them: the series
    /// "Saga (2012)" is the series Saga of the run begun in 2012, "Akira v2" the second
    /// run of Akira, and the number "v2" the volume 2. Nil for a comic of no series,
    /// which is searched for by its title as the series.
    public init?(metadata: BookMetadata) {
        var name = (metadata.series ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var number = metadata.seriesNumber?.trimmingCharacters(in: .whitespaces)
        if name.isEmpty {
            name = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines)
            number = nil
        }
        guard !name.isEmpty else { return nil }
        var yearBegan: Int?
        var volume: Int?
        if let found = name.range(of: #"\s+\((\d{4})\)$"#, options: .regularExpression) {
            yearBegan = Int(name[found].filter(\.isNumber))
            name = String(name[name.startIndex..<found.lowerBound])
        } else if let found = name.range(of: #"\s+v(\d{1,3})$"#, options: .regularExpression) {
            volume = Int(name[found].filter(\.isNumber))
            name = String(name[name.startIndex..<found.lowerBound])
        }
        let asVolume = number.flatMap(ComicName.volume(in:))
        if let asVolume { number = asVolume }
        self.init(
            series: name, number: number?.isEmpty == false ? number : nil, yearBegan: yearBegan, volume: volume,
            isCollected: asVolume != nil)
    }
}

/// What to search for. Only the title, author, ISBN, ASIN and narrator are ever sent to a
/// source that knows books; a source that knows comics is sent only what `comic` holds.
public struct LookupQuery: Equatable, Sendable {
    public var title: String
    /// First author only.
    public var author: String
    public var isbn: String?
    public var asin: String?
    /// First narrator only. Sent only by the sources that can search by it, and never alone.
    public var narrator: String?
    /// True when the book has audio: sources that list a work's editions then offer the
    /// audio ones too. Nothing of it is sent.
    public var wantsAudioEditions: Bool
    /// Set when what is searched for is a comic: the sources that know comics are then
    /// asked, and those that know books only when there is an ISBN to ask them by.
    public var comic: ComicQuery?

    public init(
        title: String = "", author: String = "", isbn: String? = nil, asin: String? = nil, narrator: String? = nil,
        wantsAudioEditions: Bool = false, comic: ComicQuery? = nil
    ) {
        self.comic = comic
        self.title = title
        self.author = author
        self.isbn = isbn
        self.asin = asin
        self.narrator = narrator
        self.wantsAudioEditions = wantsAudioEditions
    }

    /// The title to search with: the words at its end that only say which edition it is,
    /// "(Unabridged)", "[Abridged]", " - Audiobook" and the like, are left out, since the
    /// sources find nothing with them. A title that is nothing else is kept.
    public static func searchTitle(_ title: String) -> String {
        TitleMatch.settingAsideEditionWords(title.trimmingCharacters(in: .whitespaces)).body
    }

    /// True when there is nothing to search with.
    public var isEmpty: Bool {
        [title, author, isbn ?? "", asin ?? ""].allSatisfy(\.isBlank)
    }
}

/// What an edition is recorded on.
public enum EditionFormat: String, Codable, Sendable {
    case digital, cassette, cd, mp3CD, other

    /// "Cassette", "MP3 CD"; "Audio" for a kind that has no name here.
    public var label: String {
        switch self {
        case .digital: "Digital"
        case .cassette: "Cassette"
        case .cd: "CD"
        case .mp3CD: "MP3 CD"
        case .other: "Audio"
        }
    }
}

/// What a source says about which edition a result is. Everything starts unknown.
public struct EditionFacts: Equatable, Sendable {
    public var format: EditionFormat?
    /// Nil when the source does not say.
    public var abridged: Bool?
    public var publisher: String?
    public var year: Int?
    /// The Audible store codes ("us", "uk") that list it, in the order asked; empty for other sources.
    public var stores: [String]
    /// True when the result's length is a catalogue's round figure ("18 hr.") and not
    /// the running time of a recording: it is compared more loosely.
    public var lengthIsNominal: Bool

    public init(
        format: EditionFormat? = nil, abridged: Bool? = nil, publisher: String? = nil, year: Int? = nil,
        stores: [String] = [], lengthIsNominal: Bool = false
    ) {
        self.lengthIsNominal = lengthIsNominal
        self.format = format
        self.abridged = abridged
        self.publisher = publisher
        self.year = year
        self.stores = stores
    }
}

/// One match a source found.
public struct LookupCandidate: Identifiable, Equatable, Sendable {
    /// "<source>:<source's own id>".
    public var id: String
    public var source: LookupSource
    /// Only what the source actually gave; everything else left empty or nil.
    public var metadata: BookMetadata
    public var coverURL: URL?
    /// A smaller picture of the same cover, for a row in a list; nil when the source has none.
    public var thumbnailURL: URL?
    /// One line to tell editions apart: "Audible · Unabridged · 16h 10m · English".
    public var note: String
    /// True when `LookupService.details(for:)` can add more (a description).
    public var hasMoreDetails: Bool
    /// Which edition this is, as far as the source says.
    public var edition: EditionFacts

    public init(id: String, source: LookupSource, metadata: BookMetadata, coverURL: URL? = nil,
                thumbnailURL: URL? = nil, note: String = "", hasMoreDetails: Bool = false,
                edition: EditionFacts = EditionFacts()) {
        self.id = id
        self.source = source
        self.metadata = metadata
        self.coverURL = coverURL
        self.thumbnailURL = thumbnailURL
        self.note = note
        self.hasMoreDetails = hasMoreDetails
        self.edition = edition
    }
}

public enum LookupError: Error, Equatable, Sendable {
    /// No connection, timed out, DNS.
    case notReachable
    /// The service answered with an error status.
    case refused(status: Int)
    /// The answer was not what was expected.
    case unreadable
}

/// What one source found, with anything it has to say about how it searched.
public struct LookupAnswer: Equatable, Sendable {
    public var candidates: [LookupCandidate]
    /// The narrator that was searched for when nothing read by them was found and the
    /// search was made again without the name: `candidates` are then other editions.
    /// Nil when the narrator was not searched for, or something was found.
    public var narratorNotFound: String?

    public init(candidates: [LookupCandidate] = [], narratorNotFound: String? = nil) {
        self.candidates = candidates
        self.narratorNotFound = narratorNotFound
    }
}

/// One source of book details.
public protocol LookupProvider: Sendable {
    var source: LookupSource { get }
    func search(_ query: LookupQuery) async throws -> [LookupCandidate]
    /// What `search` finds, with what the source says about the search itself.
    /// Default: the candidates and nothing more.
    func answer(to query: LookupQuery) async throws -> LookupAnswer
    /// The candidate with anything more the source can add. Default: unchanged.
    func details(for candidate: LookupCandidate) async throws -> LookupCandidate
}

public extension LookupProvider {
    func answer(to query: LookupQuery) async throws -> LookupAnswer {
        LookupAnswer(candidates: try await search(query))
    }

    func details(for candidate: LookupCandidate) async throws -> LookupCandidate { candidate }
}

extension String {
    var lookupTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var isBlank: Bool { lookupTrimmed.isEmpty }
    /// Trimmed, or nil when nothing is left.
    var nonBlank: String? {
        let trimmed = lookupTrimmed
        return trimmed.isEmpty ? nil : trimmed
    }
}

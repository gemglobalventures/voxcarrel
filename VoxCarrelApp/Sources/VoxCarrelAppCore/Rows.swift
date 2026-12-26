import Foundation
import VoxCarrelCore

/// One thing the sidebar can show the books of.
public enum SidebarItem: Hashable, Sendable {
    case allBooks, audiobooks, ebooks, unread, inProgress, finished, needsAttention
    /// Every book marked as owned on Audible, with or without files here.
    case onAudible
    /// Every book owned as a Kindle book. Shown only while the library has one
    /// (`AppModel.showsOnKindle`), and not one of `fixed`.
    case onKindle
    /// The books owned on Audible that have no audio file here: what is still to be
    /// brought over. Shown only while there is one and another that has its audio
    /// (`AppModel.showsNotDownloaded`), and not one of `fixed`.
    case notDownloaded
    /// The comics: books whose every file to read is a comic's archive. Shown only
    /// while the library has one (`AppModel.showsComics`), and not one of `fixed`.
    case comics
    /// Every book that has a highlight. Shown whether or not a book has one, so that
    /// the way to bringing highlights in can be found; not one of `fixed`, since it can
    /// be switched off.
    case highlights
    /// The books that have one value of a browse field. A genre is one of these:
    /// `.browse(.genre, name)` is the one way a genre is selected.
    case browse(BrowseField, String)
    /// G35: every book with a genre of this group, each once.
    case genreGroup(GenreGroup)
    /// G36: the books that have no genre.
    case noGenre
    case collection(Int64)
    /// The books one check of the library's tidiness finds.
    case tidy(TidyCheck)
    /// What to pick up now: the books being read, the next book of each series that has
    /// been begun, whether the library has it or not, and the books put there by hand.
    /// Always in the sidebar, and not one of `fixed`: its lines are in an order of
    /// their own, and some stand for books the library does not have.
    case upNext
    /// The books the library lacks of every series that has been checked, in one
    /// list. Shown only while there is one (`AppModel.showsMissingFromSeries`), and
    /// not one of `fixed`: none of its lines is a book of the library.
    case missingFromSeries
    /// The books a smart shelf holds now, by the shelf's id.
    case shelf(Int64)
    /// The books that have arrived in the watch folders and wait to be reviewed. Shown
    /// only while there is a watch folder (`AppModel.showsInbox`), and not one of `fixed`:
    /// it lists arrivals, not books of the library.
    case inbox
    /// The books the owner has hidden. Shown only while hidden books are being shown
    /// (`AppModel.showsHiddenBooks`), and not one of `fixed`: no other list has them.
    case hidden
    /// What has been read and what the library holds, in figures. A place of its own: it
    /// has no book rows, and the inspector is hidden while it is shown. Always the first
    /// line of the Library section, and not one of `fixed`.
    case statistics
    /// The books one figure of the Statistics page opens (`AppModel.statisticsPick`). Never
    /// a line of the sidebar, where Statistics stays marked while it is shown.
    case statisticsBooks
    /// Quill, the badges and the book goal, of the person picked. A place of its own, as
    /// Statistics is: no book rows, no inspector. Right after Statistics.
    case badges

    /// Whether the middle of the window shows no book rows for this item: the Inbox's
    /// arrivals, the Statistics page or the Badges page.
    public var showsNoBookRows: Bool { self == .inbox || self == .statistics || self == .badges }

    /// The eight items every library has, in sidebar order.
    public static let fixed: [SidebarItem] = [
        .allBooks, .audiobooks, .ebooks, .onAudible, .unread, .inProgress, .finished, .needsAttention,
    ]
}

/// A book as the grid and the list show it.
public struct BookRow: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var book: Book
    /// The book has an audio file, or is owned somewhere else as an audiobook (on Audible).
    public var hasAudio: Bool
    /// The book has an ebook file, or is owned somewhere else as an ebook.
    public var hasEbook: Bool
    /// Distinct formats of the audio and ebook files, in file order. Extras not included,
    /// nor anything the book is only owned as elsewhere: these are real files.
    public var formats: [FileFormat]
    /// Whether the book has any file at all. A book that has none is owned elsewhere.
    public var hasFiles: Bool
    public var coverURL: URL?
    /// When the cover's file was last written; nil when there is no cover. A cover that
    /// is replaced keeps its place, so this is what tells the new one from the old.
    public var coverModified: Date?
    /// True when any file's tags could not be written last time.
    public var hasWriteProblem: Bool
    /// Where the book's files that are not in the library folder are: those of a book
    /// that was catalogued where it was found. Empty for a filed book.
    public var outsideFiles: [String]
    /// How many of the book's files state a length they do not have (`BookFile.lengthProblem`).
    public var lengthProblemFiles: Int
    /// How many of those have a header that can be repaired.
    public var repairableLengthFiles: Int
    /// How many of the book's files have a length that could not be measured
    /// (`BookFile.lengthUnmeasured`): the book's length is then not to be relied on.
    public var unmeasuredLengthFiles: Int
    /// Not nil for a row that stands for a book the library does not have: one that
    /// Audible's list of the series shown has and the library lacks. Such a row has a
    /// negative id, which is no book's, and no files, cover or copies.
    public var missing: MissingEntry?
    /// For such a row, whose list the book is on: "Audible", "Hardcover", "Wikidata".
    public var missingListOwner: String?
    /// For a book of a series that has been checked against Audible, how the book
    /// stands with Audible's list when that is worth saying: "Audible: #7" when Audible
    /// numbers it differently, "Not on Audible's list" when the list does not have it.
    /// Nil otherwise, and wherever the rows are not those of such a series.
    public var seriesNote: String?
    /// How many highlights the book has.
    public var highlightCount = 0
    /// True for a book kept where its files are whose files cannot be reached now:
    /// the drive they are on is not connected.
    public var isOutOfReach = false

    /// Whether the book has an audio file, and is not only owned as an audiobook elsewhere.
    public var hasAudioFiles: Bool { formats.contains { $0.defaultRole == .audio } }

    /// Whether the row stands for a book the library does not have.
    public var isMissing: Bool { missing != nil }

    /// Whether Convert to EPUB is offered for the book: it has files in a folder of its
    /// own in the library, one of them an ebook of a kind an EPUB can be made of, and
    /// no EPUB among them yet.
    public var canConvertToEPUB: Bool {
        hasFiles && book.folderPath != nil && outsideFiles.isEmpty && !formats.contains(.epub)
            && formats.contains(where: \.convertsToEPUB)
    }

    public init(
        id: Int64, book: Book, hasAudio: Bool, hasEbook: Bool, formats: [FileFormat], coverURL: URL?,
        coverModified: Date? = nil, hasWriteProblem: Bool, outsideFiles: [String] = [], hasFiles: Bool = true,
        lengthProblemFiles: Int = 0, repairableLengthFiles: Int = 0, unmeasuredLengthFiles: Int = 0,
        missing: MissingEntry? = nil
    ) {
        self.missing = missing
        self.unmeasuredLengthFiles = unmeasuredLengthFiles
        self.lengthProblemFiles = lengthProblemFiles
        self.repairableLengthFiles = repairableLengthFiles
        self.outsideFiles = outsideFiles
        self.hasFiles = hasFiles
        self.id = id
        self.book = book
        self.hasAudio = hasAudio
        self.hasEbook = hasEbook
        self.formats = formats
        self.coverURL = coverURL
        self.coverModified = coverModified
        self.hasWriteProblem = hasWriteProblem
    }
}

/// One file of a book as the inspector shows it.
public struct FileRow: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var file: BookFile
    public var url: URL
    /// Last path component.
    public var name: String
    public var isMissing: Bool
    /// Roles this file's format may take.
    public var allowedRoles: [FileRole]

    public init(id: Int64, file: BookFile, url: URL, name: String, isMissing: Bool, allowedRoles: [FileRole]) {
        self.id = id
        self.file = file
        self.url = url
        self.name = name
        self.isMissing = isMissing
        self.allowedRoles = allowedRoles
    }

    /// True for a file of a book kept where its files are, outside the library folder.
    public var isKeptOutside = false
    /// The chapters inside the file, where they have been read: those of a book's first
    /// audio file.
    public var chapters: [Chapter] = []
    /// What can be mended in the file. Empty until it has been worked out, which is done for
    /// the inspected book only, after it is shown (`AppModel.workOutMends`).
    public var mends = FileMends()

    /// What is said under a file that cannot be found; nil for one that is there. A
    /// file kept outside the library may only be on a drive that is not connected, so
    /// it is not called missing.
    public var missingText: String? {
        guard isMissing else { return nil }
        return isKeptOutside
            ? "This file cannot be reached: its drive may not be connected."
            : "This file is missing."
    }

    /// What is wrong with the file's length header, in words; nil when nothing is.
    public var lengthProblemText: String? {
        file.lengthProblem.map(LengthText.problem)
    }

    /// What Check Files and listening through it found wrong with the file, a sentence a
    /// finding; empty when nothing was found or the file has not been read.
    public var checkFindingTexts: [String] {
        (file.checked?.allFindings ?? []).map { FileCheckText.sentence($0, chapters: chapters) }
    }

    /// What is said of damaged sound in the file that was filled with silence; nil when none was.
    public var filledWithSilenceText: String? {
        file.checked?.filled.map { FileCheckText.filledWithSilence($0.damage, chapters: chapters) }
    }

    /// Whether Check Files found something in this EPUB that can be mended without
    /// changing anything a reader sees.
    public var canBeRepaired: Bool {
        file.format == .epub && file.role == .ebook && !isMissing && EpubRepair.canMend(file.checked?.findings ?? [])
    }

    /// Said when the file's length could not be measured, so nothing is known to be
    /// wrong with its header and there is nothing to repair; nil otherwise.
    public var lengthUnmeasuredText: String? {
        file.lengthProblem == nil && file.lengthUnmeasured != nil ? LengthText.unmeasured : nil
    }

    /// The roles `LibraryService.setRole` accepts for a format: an audio format is always
    /// audio; every ebook format is an ebook or an extra; a comic is only ever read.
    public static func allowedRoles(for format: FileFormat) -> [FileRole] {
        format.defaultRole == .audio ? [.audio] : format.isComic ? [.ebook] : [.ebook, .extra]
    }
}

/// One chapter of an audiobook as the inspector lists it.
public struct ChapterLine: Equatable, Identifiable, Sendable {
    /// Its place in the book, from 1.
    public var id: Int
    /// Its own title, or "Chapter 3" when it has none.
    public var title: String
    /// Where it starts: "0:00", "12:34", "1:02:03".
    public var startText: String

    public init(id: Int, title: String, startText: String) {
        self.id = id
        self.title = title
        self.startText = startText
    }

    /// A time from the start of a book, to the second.
    public static func clock(_ seconds: Double) -> String {
        let whole = seconds.isFinite && seconds > 0 ? Int(seconds.rounded(.down)) : 0
        let (hours, minutes, rest) = (whole / 3600, (whole % 3600) / 60, whole % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// The chapters as lines, in the order given.
    public static func lines(_ chapters: [Chapter]) -> [ChapterLine] {
        chapters.enumerated().map { index, chapter in
            let title = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return ChapterLine(
                id: index + 1, title: title.isEmpty ? "Chapter \(index + 1)" : title, startText: clock(chapter.start))
        }
    }
}

/// Everything the inspector shows about one book.
public struct BookDetail: Equatable, Sendable {
    public var row: BookRow
    public var files: [FileRow]
    /// Of the first audio file; 0 when there is none or it cannot be read.
    public var chapterCount: Int
    public var collectionIds: Set<Int64>
    /// What the library's folder pattern needs and the book lacks, so that it cannot be
    /// filed; empty when it lacks nothing. Nil when that has not been worked out.
    public var missingForFiling: [FolderToken]?
    /// Why the book is not, and cannot now be, filed where the library's folder layout
    /// files it, as the library says it; nil when nothing stands in its way, or that
    /// has not been worked out.
    public var unfiledReason: String?
    /// PH29: when the book was last sent to the phone; nil when it never was, or that
    /// has not been read.
    public var lastSent: Date?
    /// MG5: the other book to offer a merge with, when this one is flagged because the
    /// folder it belongs in is that book's; nil otherwise, or when that has not been read.
    public var mergeOffer: MergeOffer?
    /// The book's highlights, in the order of the book; empty until they have been read.
    public var highlights: [Highlight] = []
    /// How many marks each other person made of the book, by their id; empty for none.
    public var othersMarkCounts: [Int64: Int] = [:]
    /// The chapters of the first audio file, in order; empty when it has none.
    public var chapters: [ChapterLine] = []
    /// The other editions of this book that the library has, each as its title and
    /// what sets it apart: "Der Wüstenplanet (German)". Empty for a book that stands alone.
    public var otherEditions: [String] = []
    /// The times the book was read to the end, oldest first, those of unknown date last.
    public var readings: [Reading] = []
    /// The sittings with the book that were brought in from elsewhere; empty for none.
    public var sessions: [ReadingSession] = []

    /// "Other editions here: Der Wüstenplanet (German); Dune (read by Simon Vance)";
    /// nil for a book that stands alone.
    public var editionsText: String? {
        otherEditions.isEmpty ? nil : "Other editions here: " + otherEditions.joined(separator: "; ")
    }

    public init(row: BookRow, files: [FileRow], chapterCount: Int, collectionIds: Set<Int64>) {
        self.row = row
        self.files = files
        self.chapterCount = chapterCount
        self.collectionIds = collectionIds
    }
}

/// One check of the library's tidiness that finds something, or would had the owner not
/// let its books off, as the sidebar lists it.
public struct TidyLine: Equatable, Identifiable, Sendable {
    public var check: TidyCheck
    /// How many books it finds.
    public var count: Int
    /// How many more it would find that the owner has let off it.
    public var letOff = 0

    public var id: String { check.rawValue }
    public var item: SidebarItem { .tidy(check) }
}

/// What the sidebar shows.
public struct SidebarData: Equatable, Sendable {
    /// What is untidy about the library: the checks that find something, in their own
    /// order. Empty for a library with nothing to tidy.
    public var tidy: [TidyLine] = []
    /// The eight fixed items, each with its number of books (zero included).
    public var counts: [SidebarItem: Int]
    /// Every browse field's values, sorted ignoring case; blank values left out. For
    /// genres: the genres that have books, in the order the sidebar's tree shows them.
    public var browse: [BrowseField: [String]]
    public var collections: [BookCollection]
    /// The library's list of genres, those merged away included, each with its number
    /// of books: by group, the built-in ones in their own order, then the owner's own.
    public var genres: [GenreEntry]
    /// G35: how many books have a genre of each group, each book counted once.
    public var genreGroupCounts: [GenreGroup: Int]
    /// G36: how many books have no genre.
    public var noGenreCount: Int
    /// G13: how many books have files whose genre tag differs from what would be written.
    public var genreFilesToUpdate: Int
    /// The length of all the library's audio, in seconds, for the status bar.
    public var audioSeconds: Double = 0
    /// What the library's files take on disk, in bytes, for the status bar. Files that
    /// cannot be found count for nothing.
    public var diskBytes: Int64 = 0
    /// The smart shelves, in their order.
    public var shelves: [SmartShelf] = []
    /// How many books each shelf holds now, by the shelf's id.
    public var shelfCounts: [Int64: Int] = [:]
    /// How many lines Up Next has, those for books the library does not have included.
    public var upNextCount = 0
    /// How many books the checked series' lists say the library lacks, hidden ones left out.
    public var missingFromSeriesCount = 0
    /// The books that were put on Up Next by hand.
    public var upNextQueued: Set<Int64> = []
    /// Every tag a book has, sorted ignoring case.
    public var tags: [String] = []
    /// How many books are owned on Kindle.
    public var kindleCount = 0
    /// How many books owned on Audible have no audio file here.
    public var notDownloadedCount = 0
    /// The fields the owner has defined for the books of this library, in their order.
    public var fields: [CustomField] = []
    /// How many books are comics. They are not counted among the ebooks.
    public var comicCount = 0
    /// How many books have a highlight.
    public var highlightedCount = 0
    /// How many books are hidden. Nothing else here counts them.
    public var hiddenCount = 0

    public init(
        counts: [SidebarItem: Int], browse: [BrowseField: [String]], collections: [BookCollection],
        genres: [GenreEntry] = [], genreGroupCounts: [GenreGroup: Int] = [:], noGenreCount: Int = 0,
        genreFilesToUpdate: Int = 0
    ) {
        self.counts = counts
        self.browse = browse
        self.collections = collections
        self.genres = genres
        self.genreGroupCounts = genreGroupCounts
        self.noGenreCount = noGenreCount
        self.genreFilesToUpdate = genreFilesToUpdate
    }
}

/// A smart shelf as the sidebar lists it.
public struct ShelfRow: Identifiable, Equatable, Sendable {
    public var id: Int64
    public var name: String
    /// How many books it holds now.
    public var count: Int

    /// What the sidebar selects to show the shelf's books.
    public var item: SidebarItem { .shelf(id) }

    public init(id: Int64, name: String, count: Int) {
        self.id = id
        self.name = name
        self.count = count
    }
}

/// A scanned candidate with what the review sheet needs to show beside it.
/// What reading the files to import found.
public struct ImportScan: Equatable, Sendable {
    public var seeds: [ImportSeed]
    public var skipped: [URL]
    /// Files the library already has, byte for byte: not offered again.
    public var alreadyInLibrary: [URL] = []
    /// The library's own files could not be read to compare: what is offered may
    /// include books the library has.
    public var libraryNotCompared = false
}

/// What reading a calibre library for importing found.
public struct CalibreImportScan: Equatable, Sendable {
    /// Its books as an import reviews them; nothing was skipped.
    public var scan: ImportScan
    /// What calibre says of each book beyond its files, by the book's folder in the
    /// calibre library.
    public var extras: [URL: CalibreExtras]
    /// Titles calibre lists that have no file the library keeps.
    public var withoutFiles: [String]
    /// Kinds of file that were passed over, each with how many.
    public var formatsLeftOut: [String: Int]
    /// The columns the calibre library's owner made.
    public var columns: [CalibreColumn] = []
}

public struct ImportSeed: Equatable, Sendable {
    public var candidate: CandidateBook
    /// Found in the candidate's files, or failing that beside them.
    public var cover: CoverImage?
    /// True when `cover` is a picture found beside the book, which its files do not
    /// hold: it is sent with the import so that the book gets it.
    public var coverIsFromBeside = false
    public var existingMatch: Book?
    /// IH1: how sure `existingMatch` is. Means nothing without one.
    public var matchStrength: MatchStrength = .sure
    /// IH3: whether that book has an audio file in the library, and a PDF as its ebook.
    public var matchHasAudio = false
    public var matchHasPDFEbook = false
    /// What audio that book has, in a few words; nil when none or not worked out.
    public var matchAudioText: String?
    /// What ebook that book has, by its kinds; nil when it has none.
    public var matchEbookText: String?
    /// The measured length of the candidate's one audio file; nil when it has none or
    /// several, or the file's length could not be measured.
    public var measuredAudio: MeasuredAudio?

    /// A seed whose match, when it has one, is a sure one.
    public init(
        candidate: CandidateBook, cover: CoverImage?, existingMatch: Book?, measuredAudio: MeasuredAudio? = nil
    ) {
        self.measuredAudio = measuredAudio
        self.candidate = candidate
        self.cover = cover
        self.existingMatch = existingMatch
    }

    public init(
        candidate: CandidateBook, cover: CoverImage?, match: ImportMatch?, measuredAudio: MeasuredAudio? = nil
    ) {
        self.init(candidate: candidate, cover: cover, existingMatch: match?.book, measuredAudio: measuredAudio)
        if let match {
            matchStrength = match.strength
            matchHasAudio = match.hasAudio
            matchHasPDFEbook = match.hasPDFEbook
            matchAudioText = match.audioText
            matchEbookText = match.ebookText
        }
    }

    /// The match with its strength and what the book has; nil when there is none.
    public var match: ImportMatch? {
        existingMatch.map {
            var match = ImportMatch(book: $0, strength: matchStrength, hasAudio: matchHasAudio, hasPDFEbook: matchHasPDFEbook)
            match.audioText = matchAudioText
            match.ebookText = matchEbookText
            return match
        }
    }
}

/// A library book that files being imported may be added to, how sure it is that they
/// are that book, and what the book already has.
public struct ImportMatch: Equatable, Sendable {
    public var book: Book
    public var strength: MatchStrength
    /// Whether the book has an audio file in the library.
    public var hasAudio: Bool
    /// Whether the book has a PDF as its ebook.
    public var hasPDFEbook: Bool
    /// What audio the book has, in a few words: "MP3, 3 files, about 64 kbps". Nil
    /// when it has none, or that was not worked out.
    public var audioText: String? = nil
    /// What ebook the book has, by its kinds: "MOBI", "EPUB and PDF". Nil when it has none.
    public var ebookText: String? = nil

    public init(book: Book, strength: MatchStrength, hasAudio: Bool = false, hasPDFEbook: Bool = false) {
        self.book = book
        self.strength = strength
        self.hasAudio = hasAudio
        self.hasPDFEbook = hasPDFEbook
    }
}

/// The measured length of one audio file that is waiting to be imported.
public struct MeasuredAudio: Equatable, Sendable {
    public var file: URL
    public var seconds: Double

    public init(file: URL, seconds: Double) {
        self.file = file
        self.seconds = seconds
    }
}

/// How much a list of books has changed.
public enum RowsChange {
    /// The most books that may come and go in a small change.
    public static let limit = 20

    /// True when no more than `limit` books were removed, inserted or moved to another
    /// place among the rest.
    ///
    /// A table can take a small change as it is: a book that moves when it is renamed,
    /// a few that come and go. Shown a list that is very different (2,000 books in the
    /// opposite order, or 1,800 more than a moment ago) it measures every row that moved
    /// before it draws again, which takes most of a minute; it is quicker by far to make
    /// the table again.
    public static func isSmall(from old: [Int64], to new: [Int64]) -> Bool {
        if old == new { return true }
        let (before, after) = (Set(old), Set(new))
        let comeAndGone = before.subtracting(after).count + after.subtracting(before).count
        guard comeAndGone <= limit else { return false }
        let stayedBefore = old.filter(after.contains)
        let stayedAfter = new.filter(before.contains)
        if stayedBefore == stayedAfter { return true }
        // The books that stayed and did not move are the longest run of them that is in
        // the same order in both lists; the rest moved.
        var place: [Int64: Int] = [:]
        for (index, id) in stayedBefore.enumerated() { place[id] = index }
        let moved = stayedAfter.count - longestRisingRun(stayedAfter.compactMap { place[$0] })
        return comeAndGone + moved <= limit
    }

    /// The length of the longest strictly rising subsequence.
    private static func longestRisingRun(_ numbers: [Int]) -> Int {
        // tails[k]: the smallest number a rising run of length k + 1 can end with.
        var tails: [Int] = []
        for number in numbers {
            var (low, high) = (0, tails.count)
            while low < high {
                let middle = (low + high) / 2
                if tails[middle] < number { low = middle + 1 } else { high = middle }
            }
            if low == tails.count { tails.append(number) } else { tails[low] = number }
        }
        return tails.count
    }
}

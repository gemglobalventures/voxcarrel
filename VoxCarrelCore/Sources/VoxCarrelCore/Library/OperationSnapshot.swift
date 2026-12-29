import Foundation

/// What undo needs to reverse one operation. Stored as JSON with the journal batch.
///
/// Every type here decodes tolerantly: a field that is absent takes its default, and a
/// field this code does not know is ignored, so adding a field later does not make data
/// already saved unreadable. A change that older code could not act on safely must raise
/// `currentVersion` instead.
struct OperationSnapshot: Codable, Equatable {
    /// The newest snapshot layout this code understands. 2 added `layoutChange`: code
    /// that does not know it would put the folders back and leave the new pattern.
    /// 3 added `merge`: code that does not know it would put the files back and leave
    /// the entries that were merged away out of the catalogue.
    /// 4 is for a snapshot holding books or files since a book had several genres:
    /// code that knows one genre text would put the files back without their genre tag.
    /// 5 added `genreList`: code that does not know it would empty the journal and
    /// leave the list and the books as the change made them.
    /// 6 is for a snapshot with mended audio files (`BookSnapshot.audioMends`): code that
    /// does not know them would take the operation back and leave the files mended. It is also
    /// for an order of parts that moved marks (`marksMoved`): such code would put the files
    /// back and leave the marks at the times they have in the other order.
    static let currentVersion = 6

    /// The oldest layout whose code can act on this snapshot safely: 1, unless it
    /// carries something only newer code knows what to do with. A snapshot with a
    /// higher version than `currentVersion` cannot be undone by this code.
    var version = 1
    /// Folder name under `layout.undoFolder` holding saved cover images for this operation.
    var token: String
    var books: [BookSnapshot]
    /// Set when the operation changed the library's folder layout: what undoing that
    /// needs. The batch's moves are then moves of whole book folders, and `books` is empty.
    var layoutChange: LayoutChangeSnapshot? {
        didSet { if layoutChange != nil { version = max(version, 2) } }
    }

    /// Set when the operation merged entries into one: what undoing that needs besides
    /// the kept book's own snapshot, which is the one in `books`.
    var merge: MergeSnapshot? {
        didSet { if merge != nil { version = max(version, 3) } }
    }

    /// Set when the operation changed the library's list of genres: the rows it
    /// touched and the genres of the books it touched, as they were. `books` is then
    /// empty, and no file was moved or written.
    var genreList: GenreListSnapshot? {
        didSet { if genreList != nil { version = max(version, 5) } }
    }

    /// When true, undo also puts back each book's read status and its dates of starting
    /// and finishing, as they were (its rating goes back as for every operation): the
    /// operation was about the reading itself. Every other operation leaves where the
    /// reader is with a book alone. Older code ignores it, and leaves those as they are.
    var restoresReading = false

    /// Finished lines the operation gave another date, as they were: undo gives them
    /// back their date, basis and detail. Older code ignores it, and leaves the new date.
    var readingLinesBefore: [ReadingLineBefore] = []

    /// Books the operation put in Up Next: undo takes them out again. Older code ignores
    /// it, and leaves them there.
    var upNextAdded: [Int64] = []

    /// Books the operation took out of Up Next: undo puts them back at the end. Older code
    /// ignores it, and leaves them out.
    var upNextRemoved: [Int64] = []

    /// Sessions and answers of Readwise Books the operation changed or removed, as they
    /// were. Older code ignores them, and leaves what the operation wrote.
    var sessionsBefore: [ReadingSession] = []
    var answersBefore: [ReadwiseAnswer] = []

    /// Set when the operation put a book's parts in order and its marks went with them: undo
    /// takes them back.
    var marksMoved: MarksMoved? {
        didSet { if marksMoved != nil { version = max(version, 6) } }
    }

    /// Set when the operation put a book's parts in order and the book had no marks to go with
    /// them. Older code ignores it, and leaves marks made since at the times they have.
    var partsOrdered: PartsOrdered?

    /// The rules of shelves that followed a genre or a person to another name. Older code
    /// ignores them, and leaves the new name in them.
    var shelfRules: [ShelfRuleChange] = []

    /// The books whose files the operation gave what had changed while their drive was away,
    /// each with whether its cover had. Undo gives the files back what they had and leaves the
    /// catalogue, so those files are behind again. Older code ignores it, and does not say so.
    var caughtUp: [Int64: Bool] = [:]

    init(token: String, books: [BookSnapshot]) {
        self.token = token
        self.books = books
        if !books.isEmpty { version = books.contains { !$0.audioMends.isEmpty } ? 6 : 4 }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        token = try c.decode(String.self, forKey: .token)
        books = try c.decodeIfPresent([BookSnapshot].self, forKey: .books) ?? []
        layoutChange = try c.decodeIfPresent(LayoutChangeSnapshot.self, forKey: .layoutChange)
        merge = try c.decodeIfPresent(MergeSnapshot.self, forKey: .merge)
        genreList = try c.decodeIfPresent(GenreListSnapshot.self, forKey: .genreList)
        restoresReading = try c.decodeIfPresent(Bool.self, forKey: .restoresReading) ?? false
        readingLinesBefore = try c.decodeIfPresent([ReadingLineBefore].self, forKey: .readingLinesBefore) ?? []
        upNextAdded = try c.decodeIfPresent([Int64].self, forKey: .upNextAdded) ?? []
        upNextRemoved = try c.decodeIfPresent([Int64].self, forKey: .upNextRemoved) ?? []
        sessionsBefore = try c.decodeIfPresent([ReadingSession].self, forKey: .sessionsBefore) ?? []
        answersBefore = try c.decodeIfPresent([ReadwiseAnswer].self, forKey: .answersBefore) ?? []
        marksMoved = try c.decodeIfPresent(MarksMoved.self, forKey: .marksMoved)
        partsOrdered = try c.decodeIfPresent(PartsOrdered.self, forKey: .partsOrdered)
        shelfRules = try c.decodeIfPresent([ShelfRuleChange].self, forKey: .shelfRules) ?? []
        caughtUp = try c.decodeIfPresent([Int64: Bool].self, forKey: .caughtUp) ?? [:]
    }

    /// The snapshot in `data`, or nil when it cannot be read or was written by newer code.
    static func usable(from data: Data) -> OperationSnapshot? {
        guard let snapshot = try? JSONDecoder().decode(OperationSnapshot.self, from: data),
              snapshot.version <= currentVersion
        else { return nil }
        return snapshot
    }
}

/// What undoing a change of folder layout needs, besides the folder moves themselves.
struct LayoutChangeSnapshot: Codable, Equatable {
    /// The pattern as the catalogue stored it before the change; nil when none was
    /// stored (the standard pattern).
    var patternTextBefore: String?
    /// Every book the change wrote: those whose folder moved, and those it flagged.
    var books: [BookBefore]

    struct BookBefore: Codable, Equatable {
        var bookId: Int64
        /// The book's folder before and after, as stored. Equal for a book that was
        /// only flagged.
        var folderBefore: String?
        var folderAfter: String?
        var needsAttentionBefore: Bool
    }
}

/// What undoing a merge of entries needs, besides the kept book's own snapshot.
struct MergeSnapshot: Codable, Equatable {
    /// The entries the merge removed, in the order they were chosen.
    var removed: [RemovedBook]
    /// The collections the kept book was put in by the merge: it was in none of them before.
    var collectionsJoined: [Int64]
    /// The removed entry whose tie to Hardcover the kept book took; nil when it took none.
    var tieTakenFrom: Int64?
    /// The kept book's own tie, when it gave way to that one.
    var keptTieBefore: HardcoverTie?
    /// Whether the kept book took a removed entry's place in Up Next, having none itself.
    var tookPlaceInUpNext = false

    /// One entry that was merged away, with everything that was attached to it.
    struct RemovedBook: Codable, Equatable {
        /// The entry as it was, with its id.
        var book: Book
        /// Its file rows as they were, with their ids.
        var files: [BookFile]
        /// Its stored cover: a file name in the undo folder, or nil for "had none".
        var storedCover: String?
        /// The collections it was in.
        var collectionIds: [Int64]
        /// The rows of its sent records, which the merge gave to the kept book.
        var sentRecordIds: [Int64]
        /// Its highlights and other people's marks of it, by their rows, which the merge
        /// gave to the kept book. Older code ignores these and the two below.
        var highlightIds: [Int64] = []
        var markIds: [Int64] = []
        /// Those of them that a phone keeps, which it is kept from taking away (see `BroughtMarks`).
        var broughtHighlightIds: [Int64] = []
        var broughtMarkIds: [Int64] = []
        /// Its tie to Hardcover, and its place in Up Next.
        var hardcoverTie: HardcoverTie?
        var upNextPosition: Int?

        init(book: Book, files: [BookFile], storedCover: String?, collectionIds: [Int64], sentRecordIds: [Int64]) {
            self.book = book
            self.files = files
            self.storedCover = storedCover
            self.collectionIds = collectionIds
            self.sentRecordIds = sentRecordIds
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // Required: without the entry there is nothing to put back.
            book = try c.decode(Book.self, forKey: .book)
            files = try c.decodeIfPresent([BookFile].self, forKey: .files) ?? []
            storedCover = try c.decodeIfPresent(String.self, forKey: .storedCover)
            collectionIds = try c.decodeIfPresent([Int64].self, forKey: .collectionIds) ?? []
            sentRecordIds = try c.decodeIfPresent([Int64].self, forKey: .sentRecordIds) ?? []
            highlightIds = try c.decodeIfPresent([Int64].self, forKey: .highlightIds) ?? []
            markIds = try c.decodeIfPresent([Int64].self, forKey: .markIds) ?? []
            broughtHighlightIds = try c.decodeIfPresent([Int64].self, forKey: .broughtHighlightIds) ?? []
            broughtMarkIds = try c.decodeIfPresent([Int64].self, forKey: .broughtMarkIds) ?? []
            hardcoverTie = try c.decodeIfPresent(HardcoverTie.self, forKey: .hardcoverTie)
            upNextPosition = try c.decodeIfPresent(Int.self, forKey: .upNextPosition)
        }
    }

    init(removed: [RemovedBook], collectionsJoined: [Int64]) {
        self.removed = removed
        self.collectionsJoined = collectionsJoined
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        removed = try c.decodeIfPresent([RemovedBook].self, forKey: .removed) ?? []
        collectionsJoined = try c.decodeIfPresent([Int64].self, forKey: .collectionsJoined) ?? []
        tieTakenFrom = try c.decodeIfPresent(Int64.self, forKey: .tieTakenFrom)
        keptTieBefore = try c.decodeIfPresent(HardcoverTie.self, forKey: .keptTieBefore)
        tookPlaceInUpNext = try c.decodeIfPresent(Bool.self, forKey: .tookPlaceInUpNext) ?? false
    }
}

struct BookSnapshot: Codable, Equatable {
    var bookId: Int64
    /// The book before the operation; nil when the operation created it.
    var bookBefore: Book?
    var filesBefore: [BookFile]
    /// Tags inside each audio or ebook file before the operation. Only files whose tags
    /// the operation really changed, and which could be read beforehand, are listed.
    var fileStates: [FileState]
    /// The cover-store image before: a file name in the undo folder, or nil for "had none".
    var storedCoverBefore: String?
    /// The first frame of each MP3 whose length header the operation rewrote, as it was.
    /// Empty for every other operation, and absent from snapshots saved before it existed.
    var headerRepairs: [HeaderRepairState]
    /// The audio files the operation mended, each with where what undoes it is kept.
    /// Empty for every other operation, and absent from snapshots saved before it existed.
    var audioMends: [AudioMendState]

    init(
        bookId: Int64, bookBefore: Book?, filesBefore: [BookFile], fileStates: [FileState],
        storedCoverBefore: String?, headerRepairs: [HeaderRepairState] = [], audioMends: [AudioMendState] = []
    ) {
        self.headerRepairs = headerRepairs
        self.audioMends = audioMends
        self.bookId = bookId
        self.bookBefore = bookBefore
        self.filesBefore = filesBefore
        self.fileStates = fileStates
        self.storedCoverBefore = storedCoverBefore
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookId = try c.decode(Int64.self, forKey: .bookId)
        bookBefore = try c.decodeIfPresent(Book.self, forKey: .bookBefore)
        filesBefore = try c.decodeIfPresent([BookFile].self, forKey: .filesBefore) ?? []
        fileStates = try c.decodeIfPresent([FileState].self, forKey: .fileStates) ?? []
        storedCoverBefore = try c.decodeIfPresent(String.self, forKey: .storedCoverBefore)
        headerRepairs = try c.decodeIfPresent([HeaderRepairState].self, forKey: .headerRepairs) ?? []
        audioMends = try c.decodeIfPresent([AudioMendState].self, forKey: .audioMends) ?? []
    }
}

/// What undo needs to put one mended audio file back.
struct AudioMendState: Codable, Equatable {
    /// Absolute path of the file.
    var path: String
    /// The name, in the operation's undo folder, of the record BookMend made of the mend.
    var undoFile: String
    /// The file's content print before it was mended; nil when it had none.
    var printBefore: String?
    /// The size and date it had right before it was mended, by which what was known of it then
    /// is known again once the mend is undone. Nil when they were not noted.
    var sizeBefore: Int64?
    var modifiedBefore: Double?

    var stampBefore: QuickFileStamp? {
        get { sizeBefore.flatMap { size in modifiedBefore.map { QuickFileStamp(size: size, modified: $0) } } }
        set { (sizeBefore, modifiedBefore) = (newValue?.size, newValue?.modified) }
    }
}

struct FileState: Codable, Equatable {
    /// Absolute path of the file after the operation.
    var pathAfter: String
    var metadataBefore: BookMetadata
    /// The file's place among the book's audio parts before the operation, or, for a file
    /// the operation brought into the library as one of several parts, the place it was
    /// given. Only decides the track tags when `trackBefore` is nil.
    var part: PartPosition?
    /// An audio file's own track title and number before the operation. Restoring puts
    /// these back exactly. Nil for other formats.
    var trackBefore: TrackTags?
    /// Set only when the operation changed the cover inside the file.
    var coverBefore: CoverBefore?
    /// Set when the operation kept the file as it was before its tags were written, so
    /// that it can be put back byte for byte.
    var original: SavedOriginal?

    init(
        pathAfter: String, metadataBefore: BookMetadata, part: PartPosition?, trackBefore: TrackTags?,
        coverBefore: CoverBefore?
    ) {
        self.pathAfter = pathAfter
        self.metadataBefore = metadataBefore
        self.part = part
        self.trackBefore = trackBefore
        self.coverBefore = coverBefore
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pathAfter = try c.decode(String.self, forKey: .pathAfter)
        // Required: writing an empty stand-in back would wipe the file's tags.
        metadataBefore = try c.decode(BookMetadata.self, forKey: .metadataBefore)
        part = try c.decodeIfPresent(PartPosition.self, forKey: .part)
        trackBefore = try c.decodeIfPresent(TrackTags.self, forKey: .trackBefore)
        coverBefore = try c.decodeIfPresent(CoverBefore.self, forKey: .coverBefore)
        original = try? c.decodeIfPresent(SavedOriginal.self, forKey: .original)
    }
}

/// A file as it was before an operation wrote into it, kept whole among the
/// operation's undo data.
struct SavedOriginal: Codable, Equatable {
    /// The kept file's name in the operation's undo folder.
    var fileName: String
    /// What the file was then.
    var before: FileStamp
    /// What the file was once the operation had written it; nil when it never was.
    var written: FileStamp?
    /// The kept file's number on its disk. Once the kept file has taken the file's
    /// place, the file has this number: that tells a file already put back from the
    /// file as written where their sizes and dates are the same (a disk that keeps
    /// dates to the second). Nil when the disk gave none.
    var keptFileNumber: UInt64?
}

/// A file's size and modification time, to the nanosecond as the disk keeps it: enough
/// to tell whether it is still the file it was at some moment.
struct FileStamp: Codable, Equatable {
    var size: Int64
    var seconds: Int64
    var nanoseconds: Int64

    /// The stamp of the file at `url` itself (a link is not followed); nil when there
    /// is nothing there.
    init?(fileAt url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        size = Int64(info.st_size)
        seconds = Int64(info.st_mtimespec.tv_sec)
        nanoseconds = Int64(info.st_mtimespec.tv_nsec)
    }

    /// The number the disk knows the file at `url` itself by; nil when there is nothing there.
    static func fileNumber(at url: URL) -> UInt64? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return UInt64(info.st_ino)
    }

    /// Whether a file with this stamp, taken right after a move, is the one that had
    /// `earlier` right before it. A move to another disk gives the file its date as that
    /// disk keeps it: to 10 milliseconds, to the second, or to two. So another date is
    /// only taken for the same when it is near enough and such a round one.
    func isMoved(from earlier: FileStamp) -> Bool {
        guard size == earlier.size else { return false }
        if self == earlier { return true }
        let apart = abs(Double(seconds) - Double(earlier.seconds) + (Double(nanoseconds) - Double(earlier.nanoseconds)) / 1_000_000_000)
        return apart < 0.001 || (apart <= 2 && nanoseconds % 10_000_000 == 0)
    }

    /// Gives the file at `url` this stamp's modification time.
    func setTime(ofFileAt url: URL) {
        var times = [
            timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
            timespec(tv_sec: Int(seconds), tv_nsec: Int(nanoseconds)),
        ]
        _ = utimensat(AT_FDCWD, url.path, &times, 0)
    }
}

enum CoverBefore: Codable, Equatable {
    /// The file had no cover.
    case none
    /// The file's cover, saved under this name in the operation's undo folder.
    case saved(fileName: String)
}

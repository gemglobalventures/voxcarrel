import Foundation

/// Performs every library operation end to end, keeping the files, the tags inside them
/// and the database consistent with one another.
///
/// Every operation follows one sequence: plan, snapshot, move files, write tags, then
/// commit the database and the undo record in a single transaction. If the commit fails,
/// the file moves are reversed, book by book; if some file cannot be put back the
/// caller is told which (`LibraryError.rollbackIncomplete`).
///
/// Calls block while they work (moving and re-tagging large files takes seconds); run them
/// off the main thread, one at a time.
public final class LibraryService {
    public let store: LibraryStore
    public let layout: LibraryLayout
    public let covers: CoverStore

    let metadataIO: FileMetadataIO
    let organiser: Organiser

    /// The longer side of each cover that has been measured, by where it is, with when
    /// the picture was last changed: `coverLongSide(of:modified:)`.
    var coverSides: [String: (modified: Date, side: Int?)] = [:]

    /// The books being brought into the library by the save that is running: kept
    /// outside until now, and filed and written like any other book by it.
    var bringingIn: Set<Int64> = []

    /// How a save puts files where they belong: moved, as ever, or copied while books
    /// are brought into the library as copies.
    var saveTransferMode: TransferMode = .move

    /// The books whose files are written even though their details are as the
    /// catalogue has them: set while changes that were held are caught up with.
    var forcedWrites: Set<Int64> = []

    /// What the newest batch of the journal allows: `undoLabel`.
    var keptUndo: KeptUndo?

    /// What each batch of the journal involves: `newestBatchInvolving`.
    var keptJournalIndex: JournalIndex?

    /// Test seam: called immediately before every `store.apply`. Throwing from it stands
    /// in for a failed commit.
    var beforeCommit: (() throws -> Void)?

    /// Test seam: called once a book's files were re-encoded, before anything is looked at again.
    var afterReencode: (() throws -> Void)?

    /// How a length header is rewritten and put back. A test seam: each of its steps
    /// can be replaced.
    var headerRepair = MP3HeaderRepair()

    /// Test seam: called with each file the launch check opens to measure its length.
    var willMeasure: ((URL) -> Void)?

    /// Test seam: called with the file, and the number of bytes, of each read the
    /// launch check makes when it only looks at an MP3's length header.
    var didReadHeader: ((URL, Int) -> Void)?

    /// How Check Files looks at one audio file, and how it compares the files of a book
    /// in parts. Test seams.
    var checkAudio: (_ url: URL, _ aloneInBook: Bool, _ print: String?, _ reader: FileMetadataIO) throws -> [FileFinding] = {
        try AudioFileCheck.findings(for: $0, aloneInBook: $1, arrivedWith: $2, reader: $3)
    }
    var readParts: (_ root: URL, _ files: [URL]) throws -> [FileFinding] = {
        try AudioFaults.parts(root: $0, files: $1)
    }
    /// How a file is listened to. Test seams.
    var listening = ListenSteps()

    /// How BookMend is asked to mend one file. A test seam.
    var audioMender: AudioMender = LibraryService.mendWithBookMend

    /// How a file's track and disc numbers are read. A test seam.
    var readTrackNumber: TrackNumberReader = LibraryService.trackNumberWithBookMend

    /// How the length of a part is read for moving the marks of its book, in place of
    /// `metadataIO`. A test seam.
    var readPartLength: ((URL) throws -> Double?)?

    /// The numbers of the parts that `putPartsInOrder` is saving the order of, by file: read
    /// for choosing the order, and not read again by the save.
    var partNumbersRead: PartNumbers = [:]

    /// The books the journal holds a mend of, for the operation with this token: `booksWithMends`.
    var mendedBooks: (token: String, books: Set<Int64>?)?

    /// How often the journal has been read for which books it holds a mend of. A test seam.
    var mendLookups = 0

    /// The time now, for telling a working copy that was left behind from one in use. A test seam.
    var today: () -> Date = { Date() }

    /// Test seam: how `removeBook` sends one file to the Trash.
    var trashItem: (URL) throws -> Void = { _ = try LibraryService.moveToSystemTrash($0) }

    /// How the files under a watch folder are listed: given the folder and whether PDFs
    /// count. A test seam.
    var listWatchFolder: (_ folder: URL, _ includePDFs: Bool) -> FolderListing = {
        FolderLister().list($0, includePDFs: $1)
    }

    /// How the files under a watch folder that are kept elsewhere and not downloaded are
    /// listed: `listWatchFolder` leaves them out. A test seam.
    var listNotDownloaded: (_ folder: URL, _ includePDFs: Bool) -> [ListedFile] = {
        FolderLister().listNotDownloaded($0, includePDFs: $1)
    }

    /// Test seam: how the inbox check reads a file's tags, in place of `metadataIO`.
    var readInboxTags: ((URL) throws -> BookMetadata)?

    /// Test seam: whether names that differ only in capitalisation are different names
    /// on the library's volume. Nil asks the volume.
    var volumeIsCaseSensitive: Bool?

    /// What the library's volume said of itself, once asked.
    private var volumeNamingAsked: VolumeNaming?

    /// How names are told apart on the library's volume.
    var volumeNaming: VolumeNaming {
        if let volumeIsCaseSensitive { return VolumeNaming(caseSensitive: volumeIsCaseSensitive) }
        if let volumeNamingAsked { return volumeNamingAsked }
        let asked = VolumeNaming.of(layout.root)
        volumeNamingAsked = asked
        return asked
    }

    /// How a book folder is renamed when the folder layout changes: to a path where
    /// nothing exists, and never by copying. A test seam.
    var renameFolder: (URL, URL) throws -> Void = FolderMover.renameWithoutReplacing

    /// How a note in an operation's undo folder is given its name. A test seam.
    var renameNote: (URL, URL) throws -> Void = {
        guard rename($0.path, $1.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Which disk a folder is on (`FolderMover.volume`). A test seam.
    var volumeOfFolder: (URL) -> UInt64? = FolderMover.volumeOf

    /// How the folder renames of a change of folder layout are forced out to the disk
    /// before the catalogue is written. A test seam.
    var forceFoldersToDisk: (() -> Void)?

    /// Test seam: called once a change of folder layout (or the undoing of one) has
    /// written the catalogue, before it tidies up after itself.
    var afterLayoutCommit: (() throws -> Void)?

    /// How the library is shared with other Macs. A test seam.
    var sharing = LibrarySharing.thisMac

    /// What says to other Macs that this one is changing the library, for as long as
    /// the operation that began it does.
    weak var currentWork: LibraryWork?

    /// Books put back after a save that was cut short, before another operation began and
    /// with no one told. The next check says so.
    var savesPutBackUntold = 0

    /// The books whose files are being given what changed while their drive was away, each with
    /// whether its cover did.
    var catchingUp: [Int64: Bool] = [:]

    /// Test seam: called right before an operation is committed. Throwing from it stands in for
    /// the app stopping dead there: nothing is put back and nothing tidied up.
    var stopBeforeCommit: (() throws -> Void)?

    /// Test seam: called at each stage of a merge. Throwing from it stands in for the
    /// app stopping dead there: the merge ends at once, with nothing put back and
    /// nothing tidied up.
    var mergeCheckpoint: ((MergeCheckpoint) throws -> Void)?

    /// Test seam: called at each stage of a mend, as `mergeCheckpoint` is of a merge.
    var mendCheckpoint: ((MendCheckpoint) throws -> Void)?

    /// Test seam: the same, for putting the parts of a book in order.
    var partsOrderCheckpoint: ((PartsOrderCheckpoint) throws -> Void)?

    /// Test seam: told of each place a record or the catalogue names, right before the disk is
    /// asked about it while an interrupted mend is put right.
    var willAskDisk: ((String) -> Void)?

    /// How a file is kept whole before an edit (`saveOriginal`). A test seam.
    var keepWhole: ((URL, String) throws -> SavedOriginal)?

    /// How the journal is read for the mends it holds, in place of the store. A test seam.
    var readMends: (() throws -> [Data])?

    /// How the squared cover is put into a copy made for sending, in place of
    /// `AudioTagIO.setCover`. A test seam.
    var sendCoverWriter: ((CoverImage, URL) throws -> Void)?

    /// The size in bytes over which a send to the phone is warned of as large. A test seam.
    var sendLargeOver = LibraryService.largeSendBytes

    /// Books whose words could not be counted this time because their EPUB is not on
    /// disk: not asked for again until the library is opened afresh.
    var wordCountPassedOver = Set<Int64>()

    /// Whether a library file's contents are kept elsewhere and not on this Mac
    /// (`BookScanner.isKeptElsewhere`). Work done behind the owner's back never opens
    /// such a file, since that would fetch it. A test seam.
    var isKeptElsewhere: (URL) -> Bool = BookScanner.isKeptElsewhere

    /// Whether a details file (`metadata.opf`) is kept beside each filed book.
    public var writesDetailsFiles = true
    /// The most that is kept on disk to undo earlier operations, in bytes. When more
    /// is held, the oldest operations can no longer be undone (`trimUndoData`).
    public var undoDataLimit: Int64 = 2_000_000_000

    /// The stored folder pattern last logged as unreadable, so it is said once.
    var unreadablePatternLogged: String?

    /// What the inbox checks so far have seen of each file, to tell when it has settled.
    var inboxTracker = SettleTracker()

    /// The tags the inbox check has read, by path, each for one state of its file.
    var inboxTags: [String: InboxTags] = [:]

    /// The files the scanner passed over, by path, each as it was then: not looked at
    /// again until it changes.
    var inboxSkipped: [String: ListedFile] = [:]

    /// The arrivals of the last inbox check, by id.
    var inboxArrivals: [String: InboxArrival] = [:]

    /// Moves a file to the user's Trash; returns where it now is, when the system says.
    @discardableResult
    static func moveToSystemTrash(_ url: URL) throws -> URL? {
        var landed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &landed)
        return landed as URL?
    }

    public convenience init(store: LibraryStore) {
        self.init(store: store, metadataIO: FileMetadataIO(), organiser: Organiser())
    }

    /// As `init(store:)`, with another way of sending a file to the Trash: for an app
    /// that has its own, and for tests, which must never touch the real Trash.
    /// `trashItem` throws when the file could not be sent there.
    public convenience init(store: LibraryStore, trashItem: @escaping (URL) throws -> Void) {
        self.init(store: store)
        self.trashItem = trashItem
    }

    /// For tests: inject collaborators.
    init(store: LibraryStore, metadataIO: FileMetadataIO, organiser: Organiser) {
        self.store = store
        self.layout = LibraryLayout(root: store.libraryRoot, home: store.catalogueHome)
        self.covers = CoverStore(layout: layout)
        self.metadataIO = metadataIO
        self.organiser = organiser
    }

    /// Scans dropped files and folders using the real tags inside them. What the tags
    /// leave out is guessed from names, read with the authors and titles the library
    /// already has (`knownNames()`).
    ///
    /// - Parameter progress: Told, as the files found are held against the library's,
    ///   how many have been and how many there are: at every twentieth file, so a
    ///   handful of files says nothing.
    public func scan(_ urls: [URL], progress: ((_ done: Int, _ total: Int) -> Void)? = nil) -> ScanResult {
        // G19: what a file's genre tag comes to is for the library's list to say.
        let reader = LibraryTagReader { [self] url in inLibrary(try metadataIO.readMetadata(at: url), from: url) }
        var result = BookScanner(reader: reader, known: (try? knownNames()) ?? .none).scan(urls)
        setAsideWhatTheLibraryHolds(in: &result, progress: progress)
        return result
    }

    /// Takes out of a scan every file the library already has, and lists it under
    /// `alreadyInLibrary`; a candidate left with no audio and no ebook is dropped, its
    /// extras with it. A file is one the library has when it is byte for byte what a
    /// library file was when it arrived (`BookFile.arrivedPrint`), or holds the same
    /// sound or text as a library file, tags aside (`BookFile.contentPrint`). No
    /// library file is opened. A file kept in iCloud and not here is not read, and a
    /// file that is itself the library's is no copy of it. Nothing is set aside in a
    /// library that was told not to (`LibraryStore.knowsFilesAgain`).
    ///
    /// A file is read through only when a library file could be the same: one that
    /// shares the cheap measure of its content print, or was its size when it arrived.
    func setAsideWhatTheLibraryHolds(
        in result: inout ScanResult, progress: ((_ done: Int, _ total: Int) -> Void)? = nil
    ) {
        let arrived: [String: Int64]
        let contents: Set<String>
        let rows: [BookFile]
        do {
            guard try store.knowsFilesAgain() else { return }
            arrived = try store.arrivedPrints()
            contents = try store.contentPrints()
            guard !arrived.isEmpty || !contents.isEmpty else { return }
            rows = try store.allFiles()
        } catch {
            // Not "all new": the review says the library could not be compared.
            result.libraryNotCompared = true
            return
        }
        let own = Set(rows.filter { $0.bookId != nil }.map { Self.comparablePath(store.url(for: $0)) })
        // Only a file whose cheap measure a library file shares is read through.
        let prefixes = Set(contents.compactMap(ContentPrint.prefix(of:)))
        // A print of a file's bytes begins with its size (`BookScanner.fingerprint`).
        let arrivedSizes = Set(arrived.keys.compactMap { $0.split(separator: ":").first.flatMap { Int($0) } })
        let total = result.candidates.reduce(0) { $0 + $1.files.count }
        var done = 0
        func isHeld(_ url: URL) -> Bool {
            if let key = ContentPrint.key(of: url) {
                if prefixes.contains(key.prefix), let print = key.full(), contents.contains(print) { return true }
            }
            guard !arrived.isEmpty else { return false }
            if let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, !arrivedSizes.contains(bytes) {
                return false
            }
            guard let print = BookScanner.fingerprint(of: url) else { return false }
            return arrived[print] != nil
        }
        var kept: [CandidateBook] = []
        for var candidate in result.candidates {
            var files: [CandidateFile] = []
            for file in candidate.files {
                done += 1
                if done % 20 == 0 { progress?(done, total) }
                guard !own.contains(Self.comparablePath(file.url)), BookScanner.isOnThisMac(file.url), isHeld(file.url)
                else {
                    files.append(file)
                    continue
                }
                result.alreadyInLibrary.append(file.url)
            }
            candidate.files = files
            if files.contains(where: { $0.role != .extra }) {
                kept.append(candidate)
            } else {
                // What is left is only what came along with a book the library has.
                result.alreadyInLibrary += files.map(\.url) + candidate.copies
            }
        }
        result.candidates = kept
    }

    /// Works out the content print of up to `limit` library files that have none yet
    /// (books that came in before prints were kept), and records it. A file that
    /// cannot be found, or is kept in iCloud and not here, is left for another time.
    ///
    /// - Returns: How many files were looked at; 0 when there is nothing left to do
    ///   that can be done now.
    @discardableResult
    public func fillInContentPrints(limit: Int = 25) throws -> Int {
        // A file may be mended now that is put back later: its print would be another's.
        guard !hasInterruptedMend, !hasInterruptedPartsOrder else { return 0 }
        var done = 0
        // More are fetched than asked for, so that files that must wait do not stall the rest.
        for file in try store.filesLackingContentPrint(limit: limit * 4) {
            guard done < limit, let id = file.id else { break }
            let url = store.url(for: file)
            guard DriveProbe.shared.answers(url), FileManager.default.fileExists(atPath: url.path), BookScanner.isOnThisMac(url), !isKeptElsewhere(url)
            else { continue }
            try store.setContentPrint(ContentPrint.of(url) ?? "", forFile: id)
            done += 1
        }
        return done
    }

    /// Every author and every title in the library, normalised for comparing
    /// (`KnownNames.authorKey`, `KnownNames.titleKey`): evidence for which side of a
    /// name "A - B" is the author. One query for each.
    public func knownNames() throws -> KnownNames {
        let authors = try store.distinctValues(.authors).map(KnownNames.authorKey)
        let titles = try store.distinctTitles().map(KnownNames.titleKey)
        return KnownNames(
            authors: Set(authors.filter { !$0.isEmpty }), titles: Set(titles.filter { !$0.isEmpty }))
    }

    /// The library book a candidate belongs to, when that is sure enough to join it
    /// without asking: `existingMatch(for:)` for the candidate's details. So a candidate
    /// without an ASIN is matched by first author and title, edition words aside; one
    /// whose tags or name carry an ASIN finds the book with that Audible ID even if its
    /// title differs. A possible match (`existingMatches(for:)`) is none here.
    ///
    /// Of several matches the earliest added is returned. Books flagged as needing
    /// attention are never matched.
    public func existingMatch(for candidate: CandidateBook) throws -> Book? {
        try existingMatch(for: candidate.metadata)
    }

    // MARK: Files of a book during an operation

    /// One file of a book while an operation works on it.
    struct WorkingFile {
        // (Its kind of book is `BookKind(of:)` over a list of these.)
        /// Where the file is now; updated once it has been transferred.
        var url: URL
        var format: FileFormat
        var role: FileRole
        /// The file's row before the operation; nil for a file the operation brings in.
        var existing: BookFile?
        /// What the file held when the operation read it, before changing anything.
        /// Nil for extras (never opened) and for files that could not be read.
        var before: FileContents?
        /// An audio file's own track title and number, read together with `before`.
        var trackBefore: TrackTags?
        /// Why the last attempt to write the file's tags failed, or nil.
        var writeProblem: String?
        /// The text fields held inside the file once the operation is done.
        var holds: Set<MetadataField> = []
        /// Whether the file has a cover inside it once the operation is done.
        var holdsCover = false
        /// What undo must write back; set when this operation changed the file's tags.
        var state: FileState?
        /// True when this operation tried to write the file's tags.
        var wasWritten = false
        /// The name the file had when it was first filed as an extra (`BookFile.originalName`).
        var originalName: String?
        /// `BookFile.arrivedPrint`: as recorded, or for a file that is new to the
        /// library as it is now, before anything is written into it.
        var arrivedPrint: String?
        /// `BookFile.contentPrint`: as recorded, or for a file that is new to the
        /// library as it is now.
        var contentPrint: String?
        /// What is wrong with an MP3's length header: as just read, or, for a file the
        /// operation did not read, as recorded.
        var lengthProblem: LengthProblem?
        /// The file's size and date just before its tags were written and just after; nil
        /// when they were not. What a listen found goes over with them (`FileListen.carried`).
        var rewritten: FileRewrite?
        /// Said of a file that was written, and can no longer be put back as an earlier mend
        /// left it (`MendReason.mendNotUndoable`).
        var mendNote: String?
    }

    /// A working file for something on disk, read once unless it is an extra.
    /// - Parameters:
    ///   - existing: The file's row, when it already belongs to a library book.
    ///   - read: Pass false when the operation will not write the file's tags; the file
    ///     is then not opened at all.
    func workingFile(
        at url: URL, format: FileFormat, role: FileRole, existing: BookFile? = nil, read: Bool = true
    ) -> WorkingFile {
        var before = role == .extra || !read ? nil : try? metadataIO.read(url)
        // G18: what a file's tag comes to is for the library's list to say.
        if let read = before?.metadata { before?.metadata = inLibrary(read, from: url) }
        var file = WorkingFile(url: url, format: format, role: role, existing: existing, before: before)
        if before != nil { file.trackBefore = try? metadataIO.readTrackTags(at: url) }
        file.writeProblem = existing?.writeProblem
        file.originalName = existing?.originalName ?? (role == .extra ? url.lastPathComponent : nil)
        file.arrivedPrint = existing != nil ? existing?.arrivedPrint : BookScanner.fingerprint(of: url)
        file.contentPrint = existing != nil ? existing?.contentPrint : (ContentPrint.of(url) ?? "")
        file.holdsCover = before?.cover != nil
        file.lengthProblem = before.map(\.lengthProblem) ?? existing?.lengthProblem
        // Until it is written, a file is taken to hold what its format can, unless the
        // last write to it failed.
        if role != .extra, existing != nil, existing?.writeProblem == nil {
            file.holds = FileMetadataIO.storableFields(for: format).subtracting([.cover])
        }
        return file
    }

    /// Working files for a library book's rows, at their real current locations.
    func workingFiles(for rows: [BookFile], read: Bool = true) -> [WorkingFile] {
        rows.map {
            workingFile(at: store.url(for: $0), format: $0.format, role: $0.role, existing: $0, read: read)
        }
    }

    /// The position of each file among the book's audio parts: 1-based, in file order,
    /// and nil for everything when the book has at most one audio file.
    static func partPositions(for roles: [FileRole]) -> [PartPosition?] {
        let count = roles.filter { $0 == .audio }.count
        guard count > 1 else { return roles.map { _ in nil } }
        var index = 0
        return roles.map { role in
            guard role == .audio else { return nil }
            index += 1
            return PartPosition(index: index, count: count)
        }
    }

    /// Writes `metadata` into one audio or ebook file where it now is, and records the
    /// outcome on `file`: what it holds, the problem if the write failed, and the state
    /// undo needs. Extras are left alone. Never throws: a failed write does not fail the
    /// operation.
    ///
    /// - Parameters:
    ///   - part: The file's place among the audio parts now.
    ///   - restorePart: The part to give when undo writes the old tags back (see `FileState.part`).
    ///   - coverBefore: The file's cover before, already saved for undo; needed whenever
    ///     `cover` is not `.keep`.
    ///   - token: The operation's, so that an audio file of a book the journal holds a mend
    ///     of is kept whole before it is written: undoing the operation then gives back the
    ///     very file, and the mend can be undone after it. Nil for an operation that
    ///     records no undo, or keeps the files whole itself.
    func writeTags(
        _ metadata: BookMetadata, cover: CoverChange, part: PartPosition?,
        to file: inout WorkingFile, restorePart: PartPosition?, coverBefore: CoverBefore?,
        token: String?
    ) {
        guard file.role != .extra else { return }
        file.wasWritten = true
        // Where no copy can be made the edit goes on without one, and says so. Where it is
        // not known whether the book has a mend, it is taken to have one.
        var original: SavedOriginal?
        file.mendNote = nil
        if let token, file.role == .audio, let bookId = file.existing?.bookId {
            let mended = booksWithMends(for: token)
            if mended?.contains(bookId) ?? true {
                original = try? (keepWhole ?? saveOriginal)(file.url, token)
                file.mendNote = mended == nil ? MendReason.mendMaybeNotUndoable : MendReason.mendNotUndoable
            }
        }
        defer {
            // A file that could not be written is as it was.
            if file.writeProblem != nil { file.mendNote = nil }
            if let token, let original {
                // Only where it was the file written over, and the file is as the write left
                // it: one changed from outside in between, or just after, keeps that change.
                let written = FileStamp(fileAt: file.url)
                if file.state != nil, let rewritten = file.rewritten, let written,
                   rewritten.before == QuickFileStamp(original.before), rewritten.after == QuickFileStamp(written) {
                    file.state?.original = original
                    file.state?.original?.written = written
                    file.mendNote = nil
                } else {
                    try? FileManager.default.removeItem(at: undoFolder(token).appendingPathComponent(original.fileName))
                }
            }
        }
        // The genres go into the file as the book keeps them.
        var metadata = metadata
        metadata.genres = GenreName.distinct(metadata.genres)
        do {
            let (report, rewritten) = try FileRewrite.noting(file.url) {
                try metadataIO.write(metadata, cover: cover, part: part, to: file.url)
            }
            file.rewritten = rewritten
            file.writeProblem = nil
            file.holds = Set(MetadataField.allCases).subtracting(report.notWritten).subtracting([.cover])
            let coverChanged = cover != .keep && !report.notWritten.contains(.cover)
            switch cover {
            case .keep: break
            // A file that could not take the new cover does not hold it, whatever it has.
            case .set: file.holdsCover = coverChanged
            case .remove: if coverChanged { file.holdsCover = false }
            }
            // A format that is never opened has nothing in it to put back.
            if let before = file.before, !FileMetadataIO.storableFields(for: file.format).isEmpty {
                file.state = FileState(
                    pathAfter: file.url.path, metadataBefore: before.metadata, part: restorePart,
                    trackBefore: file.trackBefore, coverBefore: coverChanged ? coverBefore : nil)
            }
        } catch {
            file.writeProblem = Self.describe(error)
            file.holds = []
            if case .set = cover { file.holdsCover = false }
        }
    }

    /// The fields that live in the database only: those no file of the book holds.
    /// `.cover` is listed when the book has a stored cover and no file has one inside.
    /// In the order of `MetadataField.allCases`.
    ///
    /// A book with no files at all has none: there is no file that "cannot hold" a field.
    static func appOnlyFields(files: [WorkingFile], hasStoredCover: Bool) -> [MetadataField] {
        guard !files.isEmpty else { return [] }
        let held = files.filter { $0.role != .extra }
        return MetadataField.allCases.filter { field in
            if field == .cover {
                return hasStoredCover && !held.contains { $0.holdsCover }
            }
            return !held.contains { $0.holds.contains(field) }
        }
    }

    /// The genre tag a book's files hold once an operation is done with them
    /// (`Book.genreTag`): the book's genres as a tag, when every file that can hold a
    /// genre was written by the operation and took it; otherwise `recorded`, what was
    /// known before. So a book one of whose files could not be written is still known
    /// to differ from its files.
    static func genreTag(after files: [WorkingFile], of book: Book, recorded: String?) -> String? {
        let holders = files.filter {
            $0.role != .extra && FileMetadataIO.storableFields(for: $0.format).contains(.genre)
        }
        guard !holders.isEmpty, holders.allSatisfy({ $0.wasWritten && $0.holds.contains(.genre) }) else {
            return recorded
        }
        return GenreTag.text(book.genres)
    }

    /// The genre tag of files being brought in, as they were read: that of the first,
    /// in filing order, that has one.
    static func genreTagRead(from files: [WorkingFile]) -> String? {
        (files.filter { $0.role == .audio } + files.filter { $0.role == .ebook })
            .lazy.compactMap { $0.before?.metadata.genreSource }.first
    }

    /// The database rows for a book's files, in the given order. A file that has not
    /// moved keeps its stored path exactly as it was.
    func bookFiles(_ files: [WorkingFile]) -> [BookFile] {
        files.enumerated().map { index, file in
            let unmoved = file.existing.flatMap { store.url(for: $0) == file.url ? $0.path : nil }
            var row = BookFile(
                path: unmoved ?? store.storedPath(for: file.url), format: file.format, role: file.role,
                position: index)
            row.writeProblem = file.writeProblem
            row.originalName = file.originalName
            row.arrivedPrint = file.arrivedPrint
            row.contentPrint = file.contentPrint
            // Rows are made afresh, so what is not named here is lost at the next save.
            row.earlierPrints = file.existing?.earlierPrints ?? []
            row.lengthProblem = file.role == .audio ? file.lengthProblem : nil
            if file.role == .audio {
                // The stamp of the check is left as it was, so that a file written into is
                // read again; a listen goes over to the file as its tags were written.
                row.checked = file.existing?.checked
                if let rewritten = file.rewritten, let listen = row.checked?.listen {
                    row.checked?.listen = listen.carried(over: rewritten)
                }
                if let before = file.before {
                    // As just read, and for the file as the operation leaves it.
                    row.lengthUnmeasured = before.lengthCouldNotBeMeasured
                        ? UnmeasuredLength(fileAt: file.url, statedSeconds: before.metadata.durationSeconds ?? 0)
                        : nil
                } else {
                    row.lengthUnmeasured = file.existing?.lengthUnmeasured
                    // A file this operation did not read is as it was when it was measured.
                    row.lengthMeasured = file.existing?.lengthMeasured
                }
            }
            return row
        }
    }

    /// The sum of the audio files' durations as read, or nil when none could be read.
    static func totalDuration(_ files: [WorkingFile]) -> Double? {
        let durations = files.filter { $0.role == .audio }.compactMap { $0.before?.metadata.durationSeconds }
        return durations.isEmpty ? nil : durations.reduce(0, +)
    }

    /// The length of a book whose files an operation has read, when a length header is
    /// involved: one of its audio files is recorded as stating the wrong length, or was
    /// just read as stating it. The length is then the sum of what was read, so that it
    /// can never stay the one a wrong header gave. Otherwise, and when not every audio
    /// file could be read (a sum over some of the parts would be wrong), `recorded`.
    static func remeasuredDuration(_ files: [WorkingFile], recorded: Double?) -> Double? {
        let audio = files.filter { $0.role == .audio }
        guard audio.contains(where: { $0.lengthProblem != nil || $0.existing?.lengthProblem != nil }),
              audio.allSatisfy({ $0.before?.metadata.durationSeconds != nil }),
              let total = totalDuration(files)
        else { return recorded }
        return total
    }

    /// The first cover found in the files as read: audio files first, then ebooks.
    static func firstCover(in files: [WorkingFile]) -> CoverImage? {
        (files.filter { $0.role == .audio } + files.filter { $0.role == .ebook })
            .lazy.compactMap { $0.before?.cover }.first
    }

    /// The problems to report for the files this operation tried to write.
    static func fileProblems(_ files: [WorkingFile]) -> [FileProblem] {
        files.filter(\.wasWritten).compactMap { file in
            (file.writeProblem ?? file.mendNote).map {
                FileProblem(file: file.url.lastPathComponent, reason: $0, isNote: file.writeProblem == nil)
            }
        }
    }

    // MARK: Undo data on disk

    func undoFolder(_ token: String) -> URL {
        layout.undoFolder.appendingPathComponent(token, isDirectory: true)
    }

    /// Saves an image among the operation's undo data; returns its file name there.
    func saveUndoImage(_ image: CoverImage, token: String) throws -> String {
        let folder = undoFolder(token)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).img"
        try image.data.write(to: folder.appendingPathComponent(name), options: .atomic)
        return name
    }

    /// An image saved with `saveUndoImage`, or nil when it is gone.
    func undoImage(named name: String, token: String) -> CoverImage? {
        guard isKept(name, token: token) else { return nil }
        return (try? Data(contentsOf: undoFolder(token).appendingPathComponent(name))).map(CoverImage.stored)
    }

    /// What to remember about a file's own cover before a write that will change it.
    /// Nil when the cover is being kept or the file could not be read.
    func coverBefore(of file: WorkingFile, change: CoverChange, token: String) throws -> CoverBefore? {
        guard change != .keep, file.role != .extra, let before = file.before else { return nil }
        guard let cover = before.cover else { return CoverBefore.none }
        return .saved(fileName: try saveUndoImage(cover, token: token))
    }

    /// Saves a book's stored cover among the undo data; nil when it has none.
    func saveStoredCoverForUndo(bookId: Int64, token: String) throws -> String? {
        guard let image = covers.image(for: bookId) else { return nil }
        return try saveUndoImage(image, token: token)
    }

    /// False where a link stands in the place of the undo folder: what it leads to is not
    /// this library's to clear.
    private var holdsUndoData: Bool {
        var info = stat()
        return lstat(layout.undoFolder.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// Removes one operation's undo data, and the undo folder itself once it is empty.
    func removeUndoData(token: String) {
        let fm = FileManager.default
        guard Self.isUndoFileName(token), holdsUndoData else { return }
        try? fm.removeItem(at: undoFolder(token))
        if let left = try? fm.contentsOfDirectory(atPath: layout.undoFolder.path), left.isEmpty {
            try? fm.removeItem(at: layout.undoFolder)
        }
    }

    /// Removes the undo data of every operation but the one named and those the
    /// journal still holds, which Undo may yet need. When the journal holds a batch
    /// whose undo data cannot be read, nothing is removed: which data is its own
    /// cannot be told.
    func discardUndoData(except token: String?) {
        let fm = FileManager.default
        guard holdsUndoData, let names = try? fm.contentsOfDirectory(atPath: layout.undoFolder.path), !names.isEmpty else { return }
        var kept: Set<String> = token.map { [$0] } ?? []
        guard let batches = try? store.batches() else { return }
        for batch in batches {
            guard let data = batch.snapshot else { continue }
            guard let snapshot = OperationSnapshot.usable(from: data) else { return }
            kept.insert(snapshot.token)
        }
        // Nor what would put right an order of parts that was cut short.
        if hasInterruptedPartsOrder {
            guard let order = readPartsOrderIntent() else { return }
            kept.insert(order.token)
        }
        // Nor saves.
        kept.formUnion(saveRecordTokens())
        // Nor a mend.
        let settled = settledMends
        for name in names where !kept.contains(name) && (!holdsMendIntent(name) || settled.contains(name)) {
            try? fm.removeItem(at: layout.undoFolder.appendingPathComponent(name))
        }
        trimUndoData(batches)
    }

    /// Keeps what is held to undo earlier operations within `undoDataLimit`: while it
    /// is more, the oldest operation leaves the journal and what was kept for it goes.
    /// The newest is never let go, however much it keeps. Some operations keep whole
    /// copies of the files they rewrote (a merge does), so twenty of them could
    /// otherwise hold a great deal of the disk.
    private func trimUndoData(_ batches: [OperationBatch]) {
        let fm = FileManager.default
        func size(of token: String) -> Int64 {
            let folder = undoFolder(token)
            guard let files = fm.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
            var total: Int64 = 0
            for case let file as URL in files {
                total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            return total
        }
        // Newest first, each with what it keeps on disk.
        var held: [(id: Int64, token: String?, bytes: Int64)] = batches.map { batch in
            let token = batch.snapshot.flatMap { OperationSnapshot.usable(from: $0)?.token }
            return (batch.id, token, token.map(size) ?? 0)
        }
        var total = held.reduce(0) { $0 + $1.bytes }
        while total > undoDataLimit, held.count > 1, let oldest = held.popLast() {
            guard (try? store.cutJournal(through: oldest.id)) != nil else { return }
            if let token = oldest.token { try? fm.removeItem(at: undoFolder(token)) }
            total -= oldest.bytes
        }
    }

    /// Writes a file's earlier tags (and cover, if the operation changed it) back into it.
    /// An audio file's own track title and number are put back exactly as they were.
    /// - Parameter path: Where the file is now.
    func restoreTags(_ state: FileState, at path: String, token: String) throws {
        let cover: CoverChange
        switch state.coverBefore {
        case nil: cover = .keep
        case .some(.none): cover = .remove
        case .some(.saved(let name)):
            // A saved image that has gone missing leaves the file's cover as it is.
            cover = undoImage(named: name, token: token).map { .set($0) } ?? .keep
        }
        try metadataIO.write(
            state.metadataBefore.asReadFromFile, cover: cover, part: state.part, restoringTrack: state.trackBefore,
            to: URL(fileURLWithPath: path))
    }

    /// Keeps a file whole, as it is now, among the operation's undo data, so that it
    /// can be put back byte for byte once its tags have been written. On the library's
    /// own (APFS) volume the copy shares the file's storage until one of them changes.
    func saveOriginal(of url: URL, token: String) throws -> SavedOriginal {
        let fm = FileManager.default
        guard let before = FileStamp(fileAt: url) else { throw OrganiserError.sourceMissing(url.path) }
        let folder = undoFolder(token)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).orig"
        let copy = folder.appendingPathComponent(name)
        try fm.copyFile(at: url, to: copy)
        // The copy is the library's own: a lock copied with it would stop it being
        // put back or cleared away. Its date is the file's, so that the file put back
        // is the file that was.
        var info = stat()
        if lstat(copy.path, &info) == 0, info.st_flags & UInt32(UF_IMMUTABLE) != 0 {
            _ = chflags(copy.path, info.st_flags & ~UInt32(UF_IMMUTABLE))
        }
        if FileStamp(fileAt: copy) != before { before.setTime(ofFileAt: copy) }
        return SavedOriginal(
            fileName: name, before: before, written: nil, keptFileNumber: FileStamp.fileNumber(at: copy))
    }

    /// Puts a file back as it was before the operation wrote into it.
    ///
    /// When the operation kept the file whole (`FileState.original`) and the file is
    /// still exactly what the operation left, the kept file takes its place, in one
    /// step: it is then byte for byte what it was. A file that has already been put
    /// back so is left alone. Otherwise (nothing was kept, the kept file has gone, or
    /// something else has changed the file since) its earlier tags are written back
    /// into it (`restoreTags`).
    /// - Parameters:
    ///   - path: Where the file is now.
    ///   - moved: For a file that was just moved there, its stamp right before and right
    ///     after: another disk may keep its date more coarsely.
    func restoreFile(
        _ state: FileState, at path: String, token: String, moved: (before: FileStamp, after: FileStamp)? = nil
    ) throws {
        if let original = state.original {
            let url = URL(fileURLWithPath: path)
            let now = FileStamp(fileAt: url)
            let kept = undoFolder(token).appendingPathComponent(original.fileName)
            // Put back by an earlier attempt: the file is the kept one itself.
            if let number = original.keptFileNumber, now == original.before,
               FileStamp.fileNumber(at: url) == number, !FileManager.default.fileExists(atPath: kept.path) {
                return
            }
            let isAsWritten = now == original.written
                || moved.map { $0.before == original.written && $0.after.isMoved(from: $0.before) && now == $0.after } ?? false
            if original.written != nil, isAsWritten, FileManager.default.fileExists(atPath: kept.path),
               putKeptFile(kept, inPlaceOf: url, before: original.before) {
                return
            }
            // Put back by an earlier attempt. (Only where the disk tells the file as it
            // was from the file as written.)
            if now == original.before, original.written != original.before { return }
        }
        try restoreTags(state, at: path, token: token)
    }

    /// Puts a file kept whole in the place of the file at `url`, in one step: the file
    /// is the old one or the new, never neither.
    /// - Returns: False when it could not be done; the file at `url` is then as it was.
    func putKeptFile(_ kept: URL, inPlaceOf url: URL, before: FileStamp) -> Bool {
        // On one volume, a rename.
        if rename(kept.path, url.path) == 0 { return true }
        // On another, a copy beside the file first, under a working copy's name.
        let beside = url.deletingLastPathComponent()
            .appendingPathComponent(".voxcarrel-\(UUID().uuidString).\(url.pathExtension)")
        if (try? FileManager.default.copyFile(at: kept, to: beside)) != nil {
            before.setTime(ofFileAt: beside)
            if rename(beside.path, url.path) == 0 { return true }
            try? FileManager.default.removeItem(at: beside)
        }
        return false
    }

    /// A file that an undo is to move back, as it was right before; or, in `moved-back`, one
    /// that is back, as it was then.
    private struct FileToMoveBack: Codable {
        var record: MoveRecord
        var stamp: FileStamp
        /// Where it was right before, when not where the operation put it: a file that was back
        /// can have been given any of the operation's names by hand since.
        var place: String?
        /// True where only its name said which file it was.
        var isByName: Bool?
    }

    /// Moves files back that took each other's names. What is at each name does not show
    /// whether an earlier attempt at the undo did that, so it is noted in the operation's undo
    /// folder: `moved-back.begun`, there before anything moves, has the size and date of each
    /// file, and `moved-back` says that all of them are back (`noteMovedBack`), with the size
    /// and date each has once its tags are (`noteAllBack`). Only what is known is noted so:
    /// what was found at a name once the sizes and dates did not settle it may be another of
    /// the files, and the next attempt would take a right repair by hand for a wrong one.
    ///
    /// With `moved-back` there a file is moved only where someone has given it another name
    /// since. Its size and date show that (`placesSince`). Where they do not settle it for
    /// every file, nothing is moved but files that plainly have their new names again
    /// (`movesInForce`): with those it begins afresh. With `moved-back.begun` alone, each file
    /// that is not back yet is moved from where it is (`placesNow`).
    /// - Returns: What each file was before it was moved, by the path the operation gave it;
    ///   nothing for a file that `moved-back` says was back already. And whether it is known
    ///   that each file is back at its own name.
    /// - Throws: `LibraryError.undoCutShort` when files may be back that the catalogue does not
    ///   know of. With any other error every file is where it was.
    private func moveBackNoting(_ records: [MoveRecord], token: String) throws -> (before: [String: FileStamp], isKnown: Bool) {
        let fm = FileManager.default
        let done = undoFolder(token).appendingPathComponent("moved-back")
        let begun = undoFolder(token).appendingPathComponent("moved-back.begun")
        let moves = records.filter { !$0.wasCopy }
        func cutShort(_ error: Error) -> LibraryError {
            error as? LibraryError ?? .undoCutShort(Self.describe(error), canTryAgain: true)
        }
        func stampsBefore(_ files: [FileToMoveBack]) -> [String: FileStamp] {
            Dictionary(files.map { ($0.record.to, $0.stamp) }, uniquingKeysWith: { first, _ in first })
        }

        // A note says what these files were, and is not to say which files they are.
        let names = Set(moves.flatMap { [$0.from, $0.to] })
        func read(_ data: Data) -> [FileToMoveBack]? {
            (try? JSONDecoder().decode([FileToMoveBack].self, from: data)).flatMap { files in
                files.allSatisfy { moves.contains($0.record) && names.contains($0.place ?? $0.record.to) } ? files : nil
            }
        }

        var files: [FileToMoveBack]?
        var afresh = records
        // What `moved-back` says, where it is there, and the files in it where they are now.
        var noted: Data?
        var renamed: [FileToMoveBack]?
        var isByName = false
        do {
            if try Self.stampNow(done) != nil {
                let data = try Data(contentsOf: done)
                noted = data
                // One that could not be written in full has no files in it. One by 1.2, or from
                // before the tags were back, has the sizes and dates from before them: a file
                // whose tags were written since is not recognised by it.
                var back = read(data) ?? []
                if back.contains(where: { $0.isByName == true }) { back = [] }
                let places = try placesSince(back)
                let areBack = zip(back, places).filter { $0.record.from == $1 }.map(\.0.record.to)
                if !back.isEmpty, !places.contains(nil) {
                    if areBack.count == back.count { return ([:], true) }
                    renamed = zip(back, places).map { FileToMoveBack(record: $0.record, stamp: $0.stamp, place: $1) }
                } else {
                    let again = Set(try movesInForce(moves, knownBack: Set(areBack)).map(\.to))
                    // The note stays as it is, and true of the files it can recognise.
                    if again.isEmpty { return ([:], false) }
                    isByName = true
                    afresh = records.filter { $0.wasCopy || again.contains($0.to) }
                }
            } else if try Self.stampNow(begun) != nil {
                let data = Result { try Data(contentsOf: begun) }
                files = (try? data.get()).flatMap(read)
                // A note that cannot be read is no hindrance where nothing was moved yet.
                if files == nil {
                    guard try movesInForce(moves).count == moves.count else {
                        _ = try data.get()
                        throw Self.cannotTell(moves, temporary: [])
                    }
                    isByName = true
                }
            }
        } catch { throw cutShort(error) }

        guard let files else {
            let files = try renamed ?? afresh.filter { !$0.wasCopy }.compactMap { record in
                try Self.stampNow(URL(fileURLWithPath: record.to)).map {
                    FileToMoveBack(record: record, stamp: $0, isByName: isByName ? true : nil)
                }
            }
            // The copies are gone already where the files were back.
            let back = renamed.map(Self.movesLeft) ?? afresh
            do {
                try fm.createDirectory(at: undoFolder(token), withIntermediateDirectories: true)
                try JSONEncoder().encode(files).write(to: begun, options: .atomic)
                if noted != nil { try fm.removeItem(at: done) }
                // The disk is to have the notes so before anything moves, whatever happens then.
                Self.forceToDisk(begun)
                Self.forceToDisk(undoFolder(token))
                try organiser.undo(back, pruneRoot: layout.root)
            } catch {
                // All or nothing: the note goes, so that it cannot hinder the next attempt. But
                // not where a file is elsewhere: one could not be taken forward again, or was
                // moved though its drive said it was not.
                let isAsItWas = files.allSatisfy {
                    (try? Self.stampNow(URL(fileURLWithPath: $0.place ?? $0.record.to)))?.isMoved(from: $0.stamp) ?? false
                }
                if case OrganiserError.rollbackIncomplete = error { throw cutShort(error) }
                guard isAsItWas else { throw cutShort(error) }
                // `moved-back` still says what the files were, and is true of those that were
                // not to be moved.
                if let noted, (try? noted.write(to: done)) == nil { throw error }
                try? fm.removeItem(at: begun)
                throw error
            }
            noteMovedBack(token)
            return (stampsBefore(files), !isByName)
        }

        do {
            let left = Self.movesLeft(zip(files, try placesNow(of: files)).map {
                FileToMoveBack(record: $0.record, stamp: $0.stamp, place: $1)
            })
            try organiser.undo(records.filter(\.wasCopy) + left, pruneRoot: layout.root)
            // All are back, so this moves nothing: it clears away the folders they were in.
            let emptied = moves.filter { !fm.fileExists(atPath: $0.to) }
            try? organiser.undo(emptied, pruneRoot: layout.root)
            noteMovedBack(token)
            return (stampsBefore(files), !files.contains { $0.isByName == true })
        } catch { throw cutShort(error) }
    }

    /// The moves that were still to be undone for these files, each from where it is.
    private static func movesLeft(_ files: [FileToMoveBack]) -> [MoveRecord] {
        files.compactMap { file in
            let place = file.place ?? file.record.to
            return place == file.record.from ? nil : MoveRecord(from: file.record.from, to: place, wasCopy: false)
        }
    }

    /// Where each of these files is, which were all back once, by its size and date: at any of
    /// the names the operation had to do with, as one of them can have been given any other's
    /// by hand. Nil for a file where that does not settle it.
    ///
    /// As a rule all are where they belong, and one look at each shows it.
    /// - Throws: When a name cannot be looked at now.
    private func placesSince(_ files: [FileToMoveBack]) throws -> [String?] {
        var bySize: [Int64: [(path: String, stamp: FileStamp)]] = [:]
        var looked = Set<String>()
        func look(at path: String) throws -> FileStamp? {
            guard looked.insert(path).inserted, let stamp = try Self.stampNow(URL(fileURLWithPath: path)) else { return nil }
            bySize[stamp.size, default: []].append((path, stamp))
            return stamp
        }
        var areBack = true
        for file in files {
            let isBack = try look(at: file.record.from)?.isMoved(from: file.stamp) ?? false
            areBack = areBack && isBack
        }
        if areBack { return files.map(\.record.from) }
        for file in files { _ = try look(at: file.record.to) }
        return Self.onePlaceEach(files.map { file in
            Set((bySize[file.stamp.size] ?? []).filter { $0.stamp.isMoved(from: file.stamp) }.map(\.path))
        })
    }

    /// The moves among these whose files plainly are where the operation put them, by the names
    /// alone; empty when that is not plain. It is where each name that only had a file before
    /// the operation is free, and every name the operation gave has a file: one that is missing
    /// may be on its way back under a temporary name.
    ///
    /// Files that exchanged their names among themselves are never among them: all of those
    /// names have a file either way.
    ///
    /// One file of a chain that was given its last name by hand looks the same as all of them
    /// having gone forward. So a chain with a file in it that is known to be back is left out.
    /// - Parameter knownBack: Where the operation put the files that are known to be back.
    /// - Throws: When a name cannot be looked at now.
    private func movesInForce(_ moves: [MoveRecord], knownBack: Set<String> = []) throws -> [MoveRecord] {
        let given = Set(moves.map(\.to))
        let onlyBefore = moves.filter { !given.contains($0.from) }
        // Free names first: a file found in the library after that shows that its drive was there.
        for move in onlyBefore {
            let url = URL(fileURLWithPath: move.from)
            guard try Self.stampNow(url) == nil else { return [] }
            // A name elsewhere looks free while its drive is away, but then so does its folder.
            if layout.relativeComponents(of: url) == nil, try Self.stampNow(url.deletingLastPathComponent()) == nil { return [] }
        }
        // From each of those names on, what took whose name.
        var byName = Dictionary(moves.map { ($0.from, $0) }, uniquingKeysWith: { first, _ in first })
        var inForce: [MoveRecord] = []
        for start in onlyBefore {
            var next: MoveRecord? = start
            var chain: [MoveRecord] = []
            while let move = next {
                guard try Self.stampNow(URL(fileURLWithPath: move.to)) != nil else { return [] }
                chain.append(move)
                next = byName.removeValue(forKey: move.to)
            }
            if !chain.contains(where: { knownBack.contains($0.to) }) { inForce += chain }
        }
        return inForce
    }

    /// Notes that the files are back, unless that is noted. Where it cannot be, the undo goes
    /// on: it matters only if the catalogue cannot be written either, and then the files
    /// themselves are looked at.
    private func noteMovedBack(_ token: String) {
        let done = undoFolder(token).appendingPathComponent("moved-back")
        guard !FileManager.default.fileExists(atPath: done.path) else { return }
        do {
            try renameNote(undoFolder(token).appendingPathComponent("moved-back.begun"), done)
        } catch {
            // Worth another way: putting tags back gives a file another size and date.
            try? Data().write(to: done)
        }
    }

    /// Notes what each of the files is now that it is back with its tags, so that it is known
    /// by that if someone gives it another name before the catalogue is written. Where that
    /// cannot be noted, it stays noted that they are back.
    private func noteAllBack(_ records: [MoveRecord], token: String) {
        do {
            let files = try records.filter { !$0.wasCopy }.compactMap { record in
                try Self.stampNow(URL(fileURLWithPath: record.from)).map { FileToMoveBack(record: record, stamp: $0) }
            }
            try JSONEncoder().encode(files).write(to: undoFolder(token).appendingPathComponent("moved-back"), options: .atomic)
        } catch {
            noteMovedBack(token)
        }
    }

    /// Where each of these files is now, after an undo that was cut short: where it was when
    /// that began, back where it belongs, or beside that under the temporary name it has on
    /// the way.
    /// A file is known by its size and date, and each is at a place of its own: where one can
    /// only be at one place, the others are not there.
    /// - Throws: When that does not settle it for every file, or a file cannot be looked at now.
    private func placesNow(of files: [FileToMoveBack]) throws -> [String] {
        // What has a temporary name, by folder and size.
        var onTheWay: [String: [Int64: [(path: String, stamp: FileStamp)]]] = [:]
        func temporary(in folder: URL) throws -> [Int64: [(path: String, stamp: FileStamp)]] {
            if let known = onTheWay[folder.path] { return known }
            var found: [Int64: [(path: String, stamp: FileStamp)]] = [:]
            if try Self.stampNow(folder) != nil {
                for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where Self.isStrandedMove(name) {
                    let url = folder.appendingPathComponent(name)
                    if let stamp = try Self.stampNow(url) { found[stamp.size, default: []].append((url.path, stamp)) }
                }
            }
            onTheWay[folder.path] = found
            return found
        }

        let possible: [Set<String>] = try files.map { file in
            var places = Set<String>()
            for path in Set([file.record.from, file.record.to, file.place ?? file.record.to]) {
                if let stamp = try Self.stampNow(URL(fileURLWithPath: path)), stamp.isMoved(from: file.stamp) { places.insert(path) }
            }
            let folder = URL(fileURLWithPath: file.record.from).deletingLastPathComponent()
            for item in try temporary(in: folder)[file.stamp.size] ?? [] where item.stamp.isMoved(from: file.stamp) {
                places.insert(item.path)
            }
            return places
        }
        let places = Self.onePlaceEach(possible)
        let settled = places.compactMap { $0 }
        guard settled.count < files.count else { return settled }
        // Those that are not settled, and those that took a place one of them may be at.
        let open = places.indices.filter { places[$0] == nil }
        let doubtful = open.reduce(into: Set<String>()) { $0.formUnion(possible[$1]) }
        let unclear = places.indices.filter { places[$0].map(doubtful.contains) ?? true }
        // Nothing is moved then, so every file on its way stays under its temporary name.
        let temporaryNames = onTheWay.values.flatMap { $0.values.joined().map(\.path) }
        throw Self.cannotTell(unclear.map { files[$0].record }, temporary: temporaryNames.sorted())
    }

    /// Which of the places it may be at each file is at, each at one of its own: where one can
    /// only be at one place, the others are not there. Nil for a file that is not settled so.
    static func onePlaceEach(_ possible: [Set<String>]) -> [String?] {
        var mayBeAt: [String: [Int]] = [:]
        for (index, places) in possible.enumerated() { for place in places { mayBeAt[place, default: []].append(index) } }

        var left = possible
        var places = [String?](repeating: nil, count: possible.count)
        var sure = left.indices.filter { left[$0].count == 1 }
        while let index = sure.popLast() {
            guard let place = left[index].first else { continue }
            places[index] = place
            for other in mayBeAt[place] ?? [] where other != index && left[other].remove(place) != nil {
                if left[other].count == 1 { sure.append(other) }
            }
        }
        return places
    }

    /// The size and date of what is at `url`, and nil where there is nothing.
    /// - Throws: When that cannot be told now.
    static func stampNow(_ url: URL) throws -> FileStamp? {
        if let stamp = FileStamp(fileAt: url) { return stamp }
        guard errno == ENOENT || errno == ENOTDIR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return nil
    }

    /// The refusal to undo moves where it cannot be told which file is which.
    private static func cannotTell(_ records: [MoveRecord], temporary: [String]) -> LibraryError {
        func list(_ items: [String]) -> String {
            let shown = items.prefix(6).joined(separator: ", ")
            return items.count > 6 ? "\(shown) and \(items.count - 6) more" : shown
        }
        let names = records.map { record in
            let url = URL(fileURLWithPath: record.to)
            return "\"\(url.lastPathComponent)\" in \"\(url.deletingLastPathComponent().lastPathComponent)\""
        }
        return .undoCutShort(
            "An earlier attempt was cut short, and this Undo cannot tell which is which among these files: \(list(names)). "
                + "They have the same size and date, or were changed since, or one of them is not there. No file was moved this time. "
                + (temporary.isEmpty ? "" : "Files that still have a temporary name: \(list(temporary)). "
                    + "They are hidden in the Finder: press ⌘⇧. (Command-Shift-full stop) there to show hidden files. ")
                + "Trying again will come to the same as long as they are so. Play the files, and in the Finder "
                + "give any that is in the wrong place the name it should have",
            canTryAgain: false)
    }

    /// Reverses one set of transfers and then puts the earlier tags back into the files,
    /// each where it then is.
    ///
    /// The transfers are reversed first, all or nothing (`Organiser.undo`): if that
    /// throws, nothing has been changed (unless it throws `OrganiserError.rollbackIncomplete`
    /// or `LibraryError.undoCutShort`) and no tag is touched. Restoring tags afterwards
    /// is best effort: a failure there is ignored. A file the operation kept whole is put
    /// back whole (`restoreFile`). A copy that is deleted is skipped; a
    /// copy that takes the place of an original that has gone gets the original's tags back.
    /// Safe to repeat. Where files took each other's names that cannot be seen from what is at
    /// each name, so with `notingMoves` it is noted in the operation's undo folder.
    /// - Parameter notingMoves: For an undo, which can be asked for again after it was cut short.
    /// - Returns: The size and date of each file put back, just before and just after, by
    ///   the path it is at then. A file that could not be put back is not among them.
    @discardableResult
    func undoFiles(
        _ records: [MoveRecord], states: [FileState], token: String, notingMoves: Bool = false
    ) throws -> [String: FileRewrite] {
        let fm = FileManager.default
        // Where a file at a record's destination is once the record is undone.
        var movedBack: [String: String] = [:]
        // Copies that are deleted (or already were), so have nothing to restore.
        var deleted = Set<String>()
        for record in records {
            if !record.wasCopy {
                movedBack[record.to] = record.from
            } else if fm.fileExists(atPath: record.to), !fm.fileExists(atPath: record.from) {
                movedBack[record.to] = record.from
            } else {
                deleted.insert(record.to)
            }
        }
        // Only a file that was kept whole is compared with what it was.
        func stamps(_ place: (String) -> String) -> [String: FileStamp] {
            states.reduce(into: [:]) { found, state in
                guard state.original != nil, movedBack[state.pathAfter] != nil else { return }
                found[state.pathAfter] = FileStamp(fileAt: URL(fileURLWithPath: place(state.pathAfter)))
            }
        }
        var before = stamps { $0 }
        let left = Set(records.map(\.from))
        let isNoted = notingMoves && !token.isEmpty && records.contains { left.contains($0.to) }
        var areKnown = false
        if isNoted {
            // What is at a name now can be another of the files, put back by an earlier attempt.
            let moved = try moveBackNoting(records, token: token)
            areKnown = moved.isKnown
            for record in records where !record.wasCopy { before[record.to] = moved.before[record.to] }
        } else {
            try organiser.undo(records, pruneRoot: layout.root)
        }
        let after = stamps { movedBack[$0] ?? $0 }
        var rewritten: [String: FileRewrite] = [:]
        for state in states where !deleted.contains(state.pathAfter) {
            let path = movedBack[state.pathAfter] ?? state.pathAfter
            var moved: (before: FileStamp, after: FileStamp)?
            if let before = before[state.pathAfter], let after = after[state.pathAfter] { moved = (before, after) }
            guard fm.fileExists(atPath: path) else { continue }
            rewritten[path] = try? FileRewrite.noting(URL(fileURLWithPath: path)) {
                try restoreFile(state, at: path, token: token, moved: moved)
            }.rewrite
        }
        if areKnown { noteAllBack(records, token: token) }
        return rewritten
    }

    // MARK: Committing

    /// Everything one operation has done on disk and wants written to the database.
    struct PendingOperation {
        /// Names this operation's undo data folder.
        var token = UUID().uuidString
        /// The record of the order of a book's parts that this operation makes, while it is on
        /// the disk (`PartsOrderIntent`).
        var partsOrder: PartsOrderIntent?
        /// True when that order could be neither made nor taken back: the book is not among
        /// those written, and the record stays, whatever becomes of the others.
        var leftPartsOut: Bool {
            partsOrder.map { order in !snapshots.contains { $0.bookId == order.bookId } } ?? false
        }
        /// True once the moves of a book of it are on the disk (`MovedBook`).
        var recordsMoves = false
        /// True when files of a book that is not among those written could not be put back: the
        /// record stays, and says where they belong.
        var leftFilesOut = false
        /// How the times of that book's marks change with the order; nil where it has none by
        /// time, or they cannot be moved.
        var partsMove: PartsMove?
        /// That order, where the book has no marks by time.
        var partsOrdered: PartsOrdered?
        var writes: [LibraryChange.BookWrite] = []
        /// One per write, in the same order. `bookId` is filled in at commit for new books.
        var snapshots: [BookSnapshot] = []
        /// One per write: what to do with the book's stored cover once it is committed.
        var storedCovers: [CoverChange] = []
        var deletedBookIds: [Int64] = []
        /// One per write: the transfers completed for that book, in the order made.
        var itemRecords: [[MoveRecord]] = []
        /// Every completed transfer, in the order made.
        var records: [MoveRecord] { itemRecords.flatMap { $0 } }
        /// For a merge: what undoing it needs besides the kept book's snapshot.
        var merge: MergeSnapshot?
        /// For a merge: the sent records that become the kept book's.
        var sentRecordMoves: [LibraryChange.SentRecordMove] = []
        /// For a merge: the collections the kept book joins.
        var membershipsAdded: [LibraryChange.Membership] = []
        /// When true, undo puts back the books' read status and dates as well.
        var restoresReading = false
        /// Finished lines the operation gives another date, as they were.
        var readingLinesBefore: [ReadingLineBefore] = []
        /// Books the operation puts at the end of Up Next, which undo takes out again.
        var upNextAdded: [Int64] = []
        /// Books the operation takes out of Up Next, which undo puts back at the end.
        var upNextRemoved: [Int64] = []
        /// Sessions and answers of Readwise Books, with those they replace as they were.
        var readwise = ReadwiseWrites()
        /// Rules of shelves that follow a person to another name.
        var shelfRules: [ShelfRuleChange] = []

        mutating func add(
            _ write: LibraryChange.BookWrite, snapshot: BookSnapshot, storedCover: CoverChange,
            records: [MoveRecord]
        ) {
            writes.append(write)
            snapshots.append(snapshot)
            storedCovers.append(storedCover)
            itemRecords.append(records)
        }
    }

    /// Commits an operation: the database rows and one journal batch carrying the moves
    /// and the snapshot, in a single `store.apply`. Then the stored covers are brought up
    /// to date and older undo data is discarded.
    ///
    /// If the commit throws, the operation is rolled back (`rollBack`) and the error
    /// rethrown; or, when some file could not be put back, `LibraryError.rollbackIncomplete`
    /// is thrown instead, naming those files.
    /// - Returns: The written books, with ids, in the order of `operation.writes`.
    func commit(_ operation: PendingOperation, label: String) throws -> [Book] {
        var change = LibraryChange()
        change.writes = operation.writes
        if operation.merge == nil {
            for (index, snapshot) in operation.snapshots.enumerated() where index < change.writes.count {
                change.writes[index].bookBefore = snapshot.bookBefore
            }
        }
        change.deletedBookIds = operation.deletedBookIds
        change.sentRecordMoves = operation.sentRecordMoves
        change.membershipsAdded = operation.membershipsAdded
        change.upNextAdded = operation.upNextAdded
        change.upNextRemoved = operation.upNextRemoved
        change.readwise = operation.readwise
        change.partsMove = operation.partsMove
        change.shelfRules = operation.shelfRules
        if operation.merge != nil { change.mergedInto = operation.writes.first?.book.id }
        change.merge = operation.merge
        change.batch = .init(label: label, moves: operation.records, snapshot: nil)

        try stopBeforeCommit?()
        let books: [Book]
        do {
            try beforeCommit?()
            try stopIfTakenOver()
            books = try store.apply(change) { written, marksMoved in
                var snapshot = OperationSnapshot(token: operation.token, books: operation.snapshots)
                snapshot.merge = operation.merge
                snapshot.restoresReading = operation.restoresReading
                snapshot.readingLinesBefore = operation.readingLinesBefore
                snapshot.upNextAdded = operation.upNextAdded
                snapshot.upNextRemoved = operation.upNextRemoved
                snapshot.sessionsBefore = operation.readwise.sessionsBefore
                snapshot.answersBefore = operation.readwise.answersBefore
                snapshot.marksMoved = marksMoved
                snapshot.partsOrdered = operation.partsOrdered
                snapshot.shelfRules = operation.shelfRules
                snapshot.caughtUp = self.catchingUp.filter { id, _ in written.contains { $0.id == id } }
                for (index, book) in written.enumerated() {
                    if let id = book.id { snapshot.books[index].bookId = id }
                }
                return try JSONEncoder().encode(snapshot)
            }.books
        } catch {
            let stranded = rollBack(operation)
            // Files that went back to their folders find their details file there again.
            refreshDetailsFiles(ofBooks: operation.snapshots.map(\.bookId))
            guard stranded.isEmpty else {
                throw LibraryError.rollbackIncomplete(cause: Self.describe(error), stranded: stranded)
            }
            throw error
        }

        // The database is committed; what follows cannot fail the operation.
        if operation.recordsMoves || operation.leftFilesOut {
            if operation.leftFilesOut {
                settleInSaveRecord(books.compactMap(\.id), token: operation.token)
            } else {
                removeSaveRecord(operation.token)
            }
        }
        for (book, cover) in zip(books, operation.storedCovers) {
            guard let id = book.id else { continue }
            switch cover {
            case .keep:
                break
            case .remove:
                try? covers.remove(for: id)
            case .set(let image):
                do {
                    try covers.set(image, for: id)
                } catch {
                    // Without a stored cover there is nothing "in the app only".
                    var corrected = book
                    corrected.appOnlyFields.removeAll { $0 == .cover }
                    try? store.update(corrected)
                }
            }
        }
        discardUndoData(except: operation.token)
        refreshDetailsFiles(ofBooks: books.compactMap(\.id))
        return books
    }

    /// Whether another Mac took this operation for one that was cut short, has put its files back
    /// and thrown its record away. A record that only cannot be reached now is still there.
    private func wasPutBackElsewhere(_ operation: PendingOperation) -> Bool {
        guard currentWork?.wasTakenAway == true else { return false }
        if operation.partsOrder != nil {
            return readPartsOrderIntent().map { $0.token != operation.token } ?? isTrulyMissing(partsOrderIntentURL)
        }
        if operation.merge != nil {
            return readMergeIntent().map { $0.token != operation.token } ?? isTrulyMissing(mergeIntentURL)
        }
        if operation.recordsMoves { return isTrulyMissing(saveRecordURL(operation.token)) }
        return operation.snapshots.contains { !$0.audioMends.isEmpty } && isTrulyMissing(mendIntentURL(operation.token))
    }

    /// Puts the disk back as it was before an operation that could not be committed:
    /// book by book, newest first, the transfers are reversed and the earlier tags written
    /// back on a best-effort basis; then the operation's undo data is removed. The cover
    /// store has not been touched yet.
    ///
    /// A book whose files cannot be put back does not stop the others.
    /// - Returns: The files that could not be put back, each as
    ///   "<where it is> (from <where it was>)"; empty when everything is as it was.
    func rollBack(_ operation: PendingOperation) -> [String] {
        let fm = FileManager.default
        var stranded: [String] = []
        var mayBePutBack = operation.leftPartsOut || operation.leftFilesOut
        // Another Mac took this for cut short, and has put back what it moved or mended. Done
        // twice, parts that exchanged names would have each other's again.
        let isBack = wasPutBackElsewhere(operation)
        if operation.recordsMoves, !isBack { noteGoingBack(token: operation.token) }
        var areBack: [Int64] = []
        for index in operation.writes.indices.reversed() {
            var records = operation.itemRecords[index]
            var states = operation.snapshots[index].fileStates
            let tookNames = !Set(records.map(\.to)).isDisjoint(with: records.map(\.from))
            if isBack, !records.isEmpty || !operation.snapshots[index].audioMends.isEmpty {
                // Only what was moved after all is still to go back, and only while the catalogue
                // has the book as it was: else the other Mac has done something with it since.
                let before = operation.snapshots[index]
                guard let rows = try? store.files(bookId: before.bookId), rows.map(\.path) == before.filesBefore.map(\.path) else { continue }
                records = records.filter { fm.fileExists(atPath: $0.to) && !fm.fileExists(atPath: $0.from) }
                if records.isEmpty { continue }
                // Where a name was another's too, the file there now may not be the one meant.
                if tookNames {
                    stranded += records.map { "\($0.to) (from \($0.from))" }
                    continue
                }
                let moved = Set(records.map(\.to))
                states = states.filter { moved.contains($0.pathAfter) }
            }
            // Length headers the operation rewrote go back first: no file was moved since.
            for repair in operation.snapshots[index].headerRepairs {
                try? headerRepair.restore(repair, at: URL(fileURLWithPath: repair.pathAfter))
            }
            // So do mended audio files.
            for mend in operation.snapshots[index].audioMends {
                switch try? undoMend(mend, token: operation.token) {
                case .undone:
                    break
                case .left(.changed), .left(.unusable):
                    stranded.append("\(mend.path) (still mended, and it cannot be put back as it was)")
                case .left(.notThere), nil:
                    mayBePutBack = true
                    stranded.append("\(mend.path) (still mended: it is put back when the library is next opened, if it can be)")
                }
            }
            do {
                try undoFiles(records, states: states, token: operation.token)
                areBack.append(operation.snapshots[index].bookId)
            } catch {
                // Parts that took each other's names are put back when the library is next opened.
                if operation.partsOrder != nil { mayBePutBack = true }
                // So are the files of a save.
                if operation.recordsMoves { mayBePutBack = true }
                // The book's files stay where the operation put them, but get their
                // earlier tags back all the same (a copy has an untouched original).
                // Not those that took each other's names: until they are back, what they are now is
                // how they are known, and they are given their tags then.
                let copies = Set(records.filter(\.wasCopy).map(\.to))
                let areMixed = operation.recordsMoves && tookNames
                for state in states
                where !areMixed && !copies.contains(state.pathAfter) && fm.fileExists(atPath: state.pathAfter) {
                    try? restoreFile(state, at: state.pathAfter, token: operation.token)
                }
                stranded += records.filter { fm.fileExists(atPath: $0.to) }.map { "\($0.to) (from \($0.from))" }
            }
        }
        // What would still put a file back is not thrown away here.
        if mayBePutBack || (isBack && hasSaveRecord(operation.token)) {
            if hasSaveRecord(operation.token) { settleInSaveRecord(areBack, token: operation.token) }
        } else {
            // One that is there now can be the other Mac's own.
            if operation.partsOrder != nil, !isBack { removePartsOrderIntent() }
            if operation.recordsMoves { removeSaveRecord(operation.token) }
            removeUndoData(token: operation.token)
        }
        return stranded
    }

    // MARK: Messages

    /// A sentence a person can read for an error from the units the service drives.
    static func describe(_ error: Error) -> String {
        func name(_ path: String) -> String { "\"\((path as NSString).lastPathComponent)\"" }
        switch error {
        case let error as OrganiserError:
            switch error {
            case .destinationExists(let path):
                return "A file named \(name(path)) already exists at the destination (\(path))"
            case .sourceMissing(let path):
                return "The file \(name(path)) could not be found (\(path))"
            case .notARegularFile(let path):
                return "\(name(path)) is not a plain file (\(path))"
            case .cannotBeChanged(let path):
                return "\(name(path)) is locked, or its folder cannot be changed (\(path))"
            case .rollbackIncomplete(let cause, let outstanding):
                let left = outstanding.map { "\(name($0.from)) is now at \($0.to)" }.joined(separator: "; ")
                return "The files could not be moved (\(cause)), and some could not be put back: \(left)"
            }
        case let error as MetadataIOError:
            switch error {
            case .unsupportedFormat(let ext):
                return "Files of type \"\(ext)\" are not supported"
            case .unreadable(let file):
                return "\(name(file)) could not be read: it may be damaged or not what its name says"
            case .locked(let file):
                return "\(name(file)) is locked, read-only or protected, so it could not be changed"
            case .notARegularFile(let file):
                return "\(name(file)) is not a plain file"
            case .verificationFailed(let reason):
                return "The changed file did not pass its checks (\(reason)), so the original was kept"
            case .cleanupFailed(let path):
                return "The file was left unchanged, but a working copy could not be removed (\(path))"
            }
        case let error as LibraryError:
            switch error {
            case .bookNotFound: return "That book is not in the library"
            case .fileNotFound: return "That file is not in the library"
            case .invalidRole: return "A file of that type cannot have that role"
            case .invalidName: return "It needs a name"
            case .nothingToUndo: return "There is nothing to undo"
            case .undoBlocked(let reason): return "Undo could not put the files back: \(reason)"
            case .undoUnfinished(let reason): return "Undo could not put all the files back yet: \(reason)"
            case .undoCutShort(let reason, _): return "Undo could not put all the files back: \(reason)"
            case .rollbackIncomplete(let cause, let stranded):
                return "The change could not be saved (\(cause)), and some files could not be put back: "
                    + stranded.joined(separator: "; ")
            case .cannotLocate(let reason): return "The file could not be put back: \(reason)"
            case .wouldLeaveNothing:
                return "That book has no files, so it must stay marked as owned somewhere"
            case .invalidDetails(let reason): return reason
            case .layoutChangeInterrupted:
                return "A change of folder layout was interrupted and has not been put right yet, so nothing "
                    + "else can be changed"
            case .booksNotReachable:
                return "The drive the books are on is not connected, so nothing that touches the files can be done"
            case .filesNotReachable(let name):
                return "\"\(name)\" cannot be reached now: the drive it is on may not be connected"
            case .libraryInUse(let mac):
                return "VoxCarrel on \(mac) is changing this library now"
            case .layoutChangeFailed(let book, let reason):
                return "The folder of \(book) could not be moved, so the folder layout was not changed: \(reason)"
            case .mergeRefused(let blocker): return describe(blocker)
            case .mergeInterrupted:
                return "A merge of books was interrupted and has not been put right yet, so nothing else can be "
                    + "changed"
            case .mendInterrupted:
                return "Mending audio files was interrupted and has not been put right yet, so nothing else can be "
                    + "changed"
            case .partsOrderInterrupted:
                return "Putting the parts of a book in order was interrupted and has not been put right yet, so "
                    + "nothing else can be changed"
            }
        default:
            return error.localizedDescription
        }
    }

    /// Why entries cannot be merged, as a sentence.
    public static func describe(_ blocker: MergeBlocker) -> String {
        switch blocker {
        case .needsTwoBooks:
            return "Merging needs two or more entries that are in the library"
        case .bothHaveAudio:
            return "More than one of these entries has audio files, and two recordings cannot be merged into one book"
        case .fileMissing(let name):
            return "The file \"\(name)\" could not be found, so it cannot be moved"
        case .nameClash(let name):
            return "Something else is already where \"\(name)\" would go, and nothing is ever replaced"
        case .layoutChangeInterrupted:
            return describe(LibraryError.layoutChangeInterrupted)
        case .mergeInterrupted:
            return describe(LibraryError.mergeInterrupted)
        case .mendInterrupted:
            return describe(LibraryError.mendInterrupted)
        case .partsOrderInterrupted:
            return describe(LibraryError.partsOrderInterrupted)
        }
    }
}
